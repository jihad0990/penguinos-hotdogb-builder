#!/usr/bin/env bash
# Run from the PenguinOS source root AFTER `repo sync`.
# Adapts the crDroid/Lineage hotdogb trees to PenguinOS (AOSPA) product naming.
set -euo pipefail

# 0) Safety net: make sure every device tree the build needs is actually on
#    disk. Run #4 synced successfully yet lunch reported
#    device/oneplus/hotdogb/lineage_hotdogb.mk and
#    hardware/qcom-caf/common/common.mk missing, so clone anything missing
#    directly (shallow) instead of trusting the batched sync alone.
clone_if_missing() {
  local path="$1" url="$2" branch="$3"
  if [ ! -d "$path" ] || [ -z "$(ls -A "$path" 2>/dev/null)" ]; then
    echo "Missing tree $path - cloning $url ($branch)"
    rm -rf "$path"
    git clone --depth=1 -b "$branch" "$url" "$path"
  else
    echo "Tree present: $path"
  fi
}
clone_if_missing device/oneplus/hotdogb https://github.com/jihad0990/android_device_oneplus_hotdogb 17.0
clone_if_missing device/oneplus/sm8150-common https://github.com/jihad0990/android_device_oneplus_sm8150-common 17.0
clone_if_missing kernel/oneplus/sm8150 https://github.com/jihad0990/Triton_kernel_sm8150_oneplus 7.3.x-A17
clone_if_missing vendor/oneplus/hotdogb https://gitlab.com/crdroidandroid/proprietary_vendor_oneplus_hotdogb 17.0
clone_if_missing vendor/oneplus/sm8150-common https://github.com/jihad0990/proprietary_vendor_oneplus_sm8150-common 17.0
clone_if_missing hardware/oplus https://github.com/jihad0990/android_hardware_oplus 17.0-extras
clone_if_missing hardware/oneplus https://github.com/jihad0990/android_hardware_oneplus 17.0
clone_if_missing packages/apps/LunarisDolby https://github.com/jihad0990/android_packages_apps_LunarisDolby 17.0
clone_if_missing device/lineage/sepolicy https://github.com/LineageOS/android_device_lineage_sepolicy lineage-24.0
clone_if_missing hardware/lineage/interfaces https://github.com/LineageOS/android_hardware_lineage_interfaces lineage-24.0
clone_if_missing hardware/qcom-caf/common https://github.com/LineageOS/android_hardware_qcom-caf_common lineage-24.0
clone_if_missing hardware/qcom-caf/sm8150/audio https://github.com/LineageOS/android_hardware_qcom_audio lineage-24.0-caf-sm8150
clone_if_missing hardware/qcom-caf/sm8150/display https://github.com/LineageOS/android_hardware_qcom_display lineage-24.0-caf-sm8150
clone_if_missing hardware/qcom-caf/sm8150/media https://github.com/LineageOS/android_hardware_qcom_media lineage-24.0-caf-sm8150

# 1) PenguinOS vendor/aospa already ships products/oneplus7t/aospa_oneplus7t.mk
#    which inherits device/oneplus/oneplus7t/device.mk (old AOSPA naming).
#    Point it at the modern hotdogb tree instead.
sed -i 's|device/oneplus/oneplus7t/device.mk|device/oneplus/hotdogb/device.mk|' \
  vendor/aospa/products/oneplus7t/aospa_oneplus7t.mk
sed -i 's|PRODUCT_DEVICE := oneplus7t|PRODUCT_DEVICE := hotdogb|' \
  vendor/aospa/products/oneplus7t/aospa_oneplus7t.mk

# 1b) Run #5 failed at lunch: vendor/aospa/target/product/aospa-target.mk
#     inherits device/qcom/common/common.mk, which hard-errors when
#     TARGET_BOARD_PLATFORM is not yet defined. AOSPA device trees define it
#     in device.mk (product phase); the crDroid hotdogb tree only defines it
#     in BoardConfigCommon.mk (board phase, too late). Define it at the top
#     of device.mk so it is set before both sm8150-common/common.mk and
#     aospa-target.mk are inherited. msmnile = sm8150 (OnePlus 7T).
if ! grep -q '^TARGET_BOARD_PLATFORM' device/oneplus/hotdogb/device.mk; then
  sed -i '1i # PenguinOS/AOSPA: qcom common needs the platform in product phase.\nTARGET_BOARD_PLATFORM := msmnile\n' \
    device/oneplus/hotdogb/device.mk
fi
grep -n '^TARGET_BOARD_PLATFORM' device/oneplus/hotdogb/device.mk

# 2) Neutralize barista dependency sync for oneplus7t. The shipped beans.xml
#    pulls old AOSPA "topaz" device/kernel/vendor trees into the same paths
#    our crDroid 17.0 trees already occupy, and barista needs a live .repo
#    (which the workflow deletes to save disk) - that is what failed run #4
#    at lunch. We pre-sync every needed tree ourselves, so empty beans =
#    barista finds nothing to brew and lunch proceeds.
cat > vendor/aospa/products/oneplus7t/beans.xml <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<manifest>
  <!-- Intentionally empty: hotdogb trees are pre-synced via local manifest. -->
</manifest>
EOF

# 3) lineage_hotdogb.mk inherits vendor/lineage config, which does not exist
#    in the PenguinOS tree. We build aospa_oneplus7t, but comment the line
#    out so product config parsing cannot trip over it.
if [ -f device/oneplus/hotdogb/lineage_hotdogb.mk ]; then
  sed -i 's|^\$(call inherit-product, vendor/lineage/.*|# vendor/lineage not present in PenguinOS tree (patched)|' \
    device/oneplus/hotdogb/lineage_hotdogb.mk
fi

# 4) BoardConfig.mk optionally includes vendor/lineage reserved-size config;
#    it is already `-include` (optional), so no change needed.
#    The common tree references Lineage HAL services
#    (vendor.lineage.health / livedisplay / touch, power-libperfmgr).
#    Those come from hardware/oplus + hardware/lineage/interfaces
#    added in the local manifest. If soong complains about missing
#    modules, check those two trees first.

# 5) Run #6 died in soong bootstrap: 92 modules are defined in BOTH
#    hardware/qcom-caf/common/Android.bp (Lineage, added by us) and
#    device/qcom/common/Android.bp (AOSPA, inherited by aospa-target.mk).
#    Strip only the duplicate-named modules from the Lineage copy, keeping
#    its unique ones (audio_kernel_headers, qti_*_headers, hidl_vendor_*
#    interfaces, ...) that the sm8150 audio/display/media HALs may need.
if [ -f hardware/qcom-caf/common/Android.bp ] && [ -f device/qcom/common/Android.bp ]; then
  python3 - <<'PYEOF'
import re
hw_path = "hardware/qcom-caf/common/Android.bp"
dev_path = "device/qcom/common/Android.bp"
dev_names = set(re.findall(r'name:\s*"([^"]+)"', open(dev_path).read()))
lines = open(hw_path).read().splitlines(keepends=True)
out, removed, i = [], [], 0
while i < len(lines):
    if re.match(r'^[A-Za-z_][A-Za-z0-9_]*\s*\{', lines[i]):
        depth, j, block = 0, i, []
        while j < len(lines):
            block.append(lines[j])
            stripped = re.sub(r'"(?:[^"\\]|\\.)*"', '""', lines[j])
            depth += stripped.count('{') - stripped.count('}')
            j += 1
            if depth <= 0:
                break
        m = re.search(r'name:\s*"([^"]+)"', ''.join(block))
        if m and m.group(1) in dev_names:
            removed.append(m.group(1))
        else:
            out.extend(block)
        i = j
    else:
        out.append(lines[i])
        i += 1
open(hw_path, 'w').write(''.join(out))
print(f"Removed {len(removed)} duplicate qcom-common modules from {hw_path}")
PYEOF
fi

# 6) Run #7 got past lunch and the qcom-common dedupe, then soong bootstrap
#    failed on the next duplicate-module set (6 duplicates + 1 unknown type):
#    a) vendor.lineage.health / health-service.default are defined by BOTH
#       vendor/aospa/interfaces/health (PenguinOS native, same lineage_health
#       soong_config) and hardware/lineage/interfaces/health (added by us).
#       Drop the Lineage copy; livedisplay/touch/power-libperfmgr stay.
#    b) vendor.qti.hardware.memtrack-service: hardware/qcom-caf/common/memtrack
#       duplicates device/qcom/vendor-common/memtrack. Drop ours.
#    c) libqti_vndfwk_detect / libvndfwk_detect_jni.qti / vndfwk.detect:
#       hardware/qcom-caf/common/fwk-detect duplicates
#       vendor/qcom/opensource/core-utils/fwk-detect. Strip only those three
#       modules, keeping CneApp.libvndfwk_detect_jni.qti_symlink which the
#       sm8150-common vendor blobs require.
#    d) csuite_test is not a recognized module type in this tree (the slim
#       step deletes test/), and its only use is a flicker test in
#       frameworks/base. Strip that one module.
rm -rf hardware/lineage/interfaces/health
rm -rf hardware/qcom-caf/common/memtrack
python3 - <<'PYEOF'
import re, os

def strip_modules(path, drop_names=(), drop_types=()):
    if not os.path.isfile(path):
        print(f"strip_modules: {path} not present, skipping")
        return
    lines = open(path).read().splitlines(keepends=True)
    out, removed, i = [], [], 0
    while i < len(lines):
        m = re.match(r'^([A-Za-z_][A-Za-z0-9_]*)\s*\{', lines[i])
        if m:
            depth, j, block = 0, i, []
            while j < len(lines):
                block.append(lines[j])
                stripped = re.sub(r'"(?:[^"\\]|\\.)*"', '""', lines[j])
                depth += stripped.count('{') - stripped.count('}')
                j += 1
                if depth <= 0:
                    break
            name_m = re.search(r'name:\s*"([^"]+)"', ''.join(block))
            name = name_m.group(1) if name_m else None
            if m.group(1) in drop_types or name in drop_names:
                removed.append(name or m.group(1))
            else:
                out.extend(block)
            i = j
        else:
            out.append(lines[i])
            i += 1
    open(path, 'w').write(''.join(out))
    print(f"Stripped {removed} from {path}")

strip_modules(
    "hardware/qcom-caf/common/fwk-detect/Android.bp",
    drop_names={"libqti_vndfwk_detect", "libvndfwk_detect_jni.qti",
                "vndfwk.detect"},
)
strip_modules(
    "frameworks/base/libs/WindowManager/Shell/tests/flicker/pip/Android.bp",
    drop_types={"csuite_test"},
)
PYEOF

# 7) Run #8 got past lunch and all duplicate-module fixes, then soong
#    bootstrap failed on namespace imports that do not exist in this tree:
#    a) hardware/lineage/interfaces/power-libperfmgr imports
#       hardware/google/pixel/power-libperfmgr, which PenguinOS does not
#       sync (Lineage trees get it from hardware/google/pixel). Clone that
#       tree and keep only power-libperfmgr, which the Lineage power
#       service links against; the rest would add unneeded modules.
#    b) hardware/oplus imports vendor/qcom/opensource/commonsys-intf/display,
#       but that tree's Android.bp declares no soong_namespace (its modules
#       are in the root namespace), so the import itself is fatal. Rather
#       than guess each case, strip every soong_namespace import that
#       points at a namespace no Android.bp in the tree defines; such an
#       import can never resolve, and the modules it meant to reach stay
#       visible through the root/ancestor namespace.
clone_if_missing hardware/google/pixel https://github.com/LineageOS/android_hardware_google_pixel lineage-24.0
if [ -d hardware/google/pixel ]; then
  find hardware/google/pixel -mindepth 1 -maxdepth 1 \
    ! -name power-libperfmgr ! -name Android.bp -exec rm -rf {} +
fi
python3 - <<'PYEOF'
import os, re

defined = set()
bp_files = []
for root, dirs, files in os.walk("."):
    dirs[:] = [d for d in dirs if d not in ("out", ".repo", ".git")]
    if "Android.bp" in files:
        path = os.path.join(root, "Android.bp")
        try:
            text = open(path, errors="ignore").read()
        except OSError:
            continue
        if "soong_namespace" in text:
            defined.add(os.path.normpath(root))
            bp_files.append(path)

for path in bp_files:
    lines = open(path, errors="ignore").read().splitlines(keepends=True)
    out, removed = [], []
    in_namespace = in_imports = False
    depth = 0
    for line in lines:
        if not in_namespace and re.match(r"\s*soong_namespace\s*\{", line):
            in_namespace, depth = True, line.count("{") - line.count("}")
            out.append(line)
            continue
        if in_namespace:
            if not in_imports and re.search(r"imports\s*:\s*\[", line):
                in_imports = True
                out.append(line)
                continue
            if in_imports:
                if "]" in line:
                    in_imports = False
                    out.append(line)
                    continue
                m = re.search(r'"([^"]+)"', line)
                if m and os.path.normpath(m.group(1)) not in defined:
                    removed.append(m.group(1))
                    continue
                out.append(line)
                continue
            depth += line.count("{") - line.count("}")
            if depth <= 0:
                in_namespace = False
            out.append(line)
            continue
        out.append(line)
    if removed:
        open(path, "w").write("".join(out))
        print(f"Stripped nonexistent namespace imports {removed} from {path}")
print(f"Namespace import check done: {len(defined)} namespaces defined")
PYEOF

# 8) Run #9 got past lunch, duplicates and namespace imports, then soong
#    bootstrap failed on 4 undefined-module errors:
#    a) hardware/qcom-caf/common header modules depend (via
#       generated_kernel_header_defaults) on qti_audio_kernel_uapi /
#       qti_display_kernel_uapi, which QTI kernel trees provide from
#       techpack/*/Android.bp. The Triton sm8150 kernel has no such
#       modules. Find where the defaults are defined, print them for the
#       log, and strip only those two missing names from it; the
#       generated kernel headers themselves still provide the includes.
#       If the defaults are not defined anywhere in this tree, bring in
#       the minimal Lineage vendor/lineage build/soong pieces that
#       define them (generated_kernel_includes + defaults).
#    b) external/rust/pica's libpica_uci_packets depends on pdl_rust,
#       which the PenguinOS manifest does not sync. Nothing in the
#       hotdogb product uses libpica, so drop that tree if pdl_rust is
#       indeed undefined.
echo "=== Section 8: kernel-header defaults / pica ==="
grep -rl --include=Android.bp 'name: "generated_kernel_header_defaults"' . \
  2>/dev/null | grep -v '^\./out/' > /tmp/gkhd-files.txt || true
echo "generated_kernel_header_defaults defined in:"
cat /tmp/gkhd-files.txt || true
if [ -s /tmp/gkhd-files.txt ]; then
  while read -r f; do
    echo "--- $f (defaults block) ---"
    grep -n -A 15 'name: "generated_kernel_header_defaults"' "$f" | head -20 || true
  done < /tmp/gkhd-files.txt
  python3 - <<'PYEOF'
import re
missing = {"qti_audio_kernel_uapi", "qti_display_kernel_uapi"}
for path in open("/tmp/gkhd-files.txt").read().split():
    text = open(path, errors="ignore").read()
    new = text
    for name in missing:
        # Remove the quoted name as a list element, with its comma.
        new = re.sub(r'\[\s*"%s"\s*\]' % re.escape(name), "[]", new)
        new = re.sub(r'"%s"\s*,\s*' % re.escape(name), "", new)
        new = re.sub(r',\s*"%s"' % re.escape(name), "", new)
        new = new.replace('"%s"' % name, '""')
    if new != text:
        open(path, "w").write(new)
        print(f"Stripped missing uapi refs from {path}")
    else:
        print(f"No uapi refs to strip in {path}")
PYEOF
else
  echo "Defaults not defined in tree - cloning minimal vendor/lineage"
  clone_if_missing vendor/lineage https://github.com/LineageOS/android_vendor_lineage lineage-24.0
  if [ -d vendor/lineage ]; then
    find vendor/lineage -mindepth 1 -maxdepth 1 \
      ! -name build ! -name tools ! -name Android.bp \
      -exec rm -rf {} +
    find vendor/lineage/build -mindepth 1 -maxdepth 1 \
      ! -name soong -exec rm -rf {} + 2>/dev/null || true
    find vendor/lineage/tools -mindepth 1 -maxdepth 1 \
      ! -name clean_headers.sh -exec rm -rf {} + 2>/dev/null || true
    ls vendor/lineage/build/soong/ vendor/lineage/tools/ || true
  fi
fi
if grep -rq --include=Android.bp 'name: "pdl_rust"' . 2>/dev/null; then
  echo "pdl_rust is defined; keeping external/rust/pica"
else
  echo "pdl_rust undefined in tree - removing external/rust/pica"
  rm -rf external/rust/pica
fi

# 9) Run #10: lunch OK, soong bootstrap failed compiling the vendor/lineage
#    generator cloned in section 8:
#      vendor/lineage/build/soong/generator/generator.go:220:46:
#      undefined: android.PathForSourceRelaxed
#    PenguinOS build/soong has no PathForSourceRelaxed; the globbed dep
#    files all exist, so PathForSource is equivalent here.
#    Also, PenguinOS never exports the lineageVarsPlugin soong config
#    (that is vendor/lineage/config/BoardConfigSoong.mk in Lineage), so
#    generated_kernel_includes / prebuilt_kernel_includes would next fail
#    analysis with "unknown variable $(KERNEL_...)". Give the generator
#    sane hotdogb defaults for every variable its Android.bp uses when
#    the soong config does not provide them.
echo "=== Section 9: vendor/lineage generator compatibility ==="
GEN_GO=vendor/lineage/build/soong/generator/generator.go
VAR_GO=vendor/lineage/build/soong/generator/variables.go
if [ -f "$GEN_GO" ]; then
  sed -i 's/android\.PathForSourceRelaxed(/android.PathForSource(/g' "$GEN_GO"
  grep -n "PathForSource" "$GEN_GO" || true
fi
if [ -f "$VAR_GO" ] && ! grep -q "hotdogbDefaults" "$VAR_GO"; then
  python3 - <<'PYEOF2'
path = "vendor/lineage/build/soong/generator/variables.go"
text = open(path).read()
text = text.replace('import (\n\t"fmt"\n', 'import (\n\t"fmt"\n\t"os"\n')
defaults = """
// hotdogbDefaults: PenguinOS does not export the lineageVarsPlugin
// soong config, so fall back to values for the OnePlus 7T build.
func hotdogbDefaults(name string) (string, bool) {
	wd, _ := os.Getwd()
	switch name {
	case "KERNEL_ARCH":
		return "arm64", true
	case "KERNEL_BUILD_OUT_PREFIX":
		return wd + "/", true
	case "KERNEL_CROSS_COMPILE":
		return "", true
	case "KERNEL_MAKE_CMD":
		return "make", true
	case "KERNEL_MAKE_FLAGS":
		return "-j4", true
	case "KERNEL_PATH":
		return "", true
	case "PATH_OVERRIDE_SOONG":
		return "PATH=" + wd + "/prebuilts/clang/host/linux-x86/clang-stable/bin:" + wd + "/prebuilts/build-tools/linux-x86/bin:$PATH", true
	case "TARGET_KERNEL_SOURCE":
		return "kernel/oneplus/sm8150", true
	case "TARGET_KERNEL_PLATFORM_TARGET":
		return "", true
	case "TARGET_PREBUILT_KERNEL_HEADERS":
		return "", true
	}
	return "", false
}
"""
text = text.replace("func lineageExpandVariables", defaults + "\nfunc lineageExpandVariables", 1)
old = "\t\tif lineageVars.IsSet(name) {\n\t\t\treturn lineageVars.String(name), nil\n\t\t}"
new = old + "\n\t\tif v, ok := hotdogbDefaults(name); ok {\n\t\t\treturn v, nil\n\t\t}"
assert old in text, "anchor not found"
text = text.replace(old, new, 1)
open(path, "w").write(text)
print("Patched", path)
PYEOF2
  grep -n "hotdogbDefaults" "$VAR_GO" | head -3 || true
fi

# 10) Run #11: soong compiled fine (generator fix worked), then analysis
#     panicked at startup:
#       panic: module type "mkdir" is already registered
#       lineage/soong/mkdir.RegisterBuildComponents .../mkdir/init.go:28
#     The minimal vendor/lineage cloned in section 8 also ships a
#     soong-lineage-mkdir plugin, but PenguinOS vendor/aospa/soong
#     already registers the identical "mkdir" module type (same code,
#     only the mkdir.mk include path differs - and section 8 deleted
#     vendor/lineage/build/core, so the Lineage copy could not work
#     anyway). Drop the Lineage mkdir plugin, keep only the generator.
echo "=== Section 10: drop duplicate lineage mkdir soong plugin ==="
LINEAGE_SOONG_BP=vendor/lineage/build/soong/Android.bp
if [ -f "$LINEAGE_SOONG_BP" ] && grep -q 'soong-lineage-mkdir' "$LINEAGE_SOONG_BP"; then
  python3 - <<'PYEOF3'
path = "vendor/lineage/build/soong/Android.bp"
lines = open(path).read().splitlines(keepends=True)
out = []
i = 0
removed = False
while i < len(lines):
    if lines[i].startswith("bootstrap_go_package {"):
        # Find the end of this block (brace counting).
        depth = 0
        j = i
        while j < len(lines):
            depth += lines[j].count("{") - lines[j].count("}")
            j += 1
            if depth == 0:
                break
        block = "".join(lines[i:j])
        if 'name: "soong-lineage-mkdir"' in block:
            removed = True
            i = j
            continue
    out.append(lines[i])
    i += 1
assert removed, "soong-lineage-mkdir block not found"
open(path, "w").write("".join(out))
print("Removed soong-lineage-mkdir from", path)
PYEOF3
  rm -rf vendor/lineage/build/soong/mkdir
  grep -n 'bootstrap_go_package' -A 2 "$LINEAGE_SOONG_BP" || true
  ls vendor/lineage/build/soong/
fi

# Drop .git dirs from any fallback clones to save disk for out/.
find device/oneplus vendor/oneplus hardware/qcom-caf hardware/oplus \
  hardware/oneplus kernel/oneplus device/lineage hardware/lineage \
  packages/apps/LunarisDolby hardware/google/pixel -maxdepth 3 -name .git -type d \
  -exec rm -rf {} + 2>/dev/null || true

echo "Patches applied. Key files:"
ls -l device/oneplus/hotdogb/lineage_hotdogb.mk \
  device/oneplus/hotdogb/device.mk \
  hardware/qcom-caf/common/common.mk
df -h / | tail -n 1
echo "Now build with:"
echo "  ./rom-build.sh oneplus7t -g    # GMS build"
echo "  ./rom-build.sh oneplus7t -l    # vanilla build"

# 11) Run #12: soong bootstrap compiled fully and the mkdir panic is gone;
#     analysis then failed on 3 undefined-module errors, all in test-only
#     Android.bp files that a vanilla ROM build does not need:
#       packages/modules/AdServices/adservices/tests/cts/Android.bp:19
#         "CtsAdServicesDeviceTestCases" depends on undefined "mts_defaults"
#       packages/modules/AdServices/adservices/libraries/collectors-helper/tests/Android.bp:20
#         "AdServicesCollectorsHelperTests" depends on undefined
#         "u_threaded_context_h_headers"
#       packages/modules/Connectivity/nearby/tests/integration/privileged/Android.bp:20
#         "NearbyIntegrationTestPrivileged" depends on undefined module
#         "NearbyIntegrationTestPrivileged"
#     Those defaults/headers live in namespaces these test files cannot see
#     in the PenguinOS tree. Drop the three test Android.bp files; nothing
#     in the ROM depends on CTS/integration test modules.
echo "=== Section 11: drop test modules with undefined deps ==="
rm -f packages/modules/AdServices/adservices/tests/cts/Android.bp \
  packages/modules/AdServices/adservices/libraries/collectors-helper/tests/Android.bp \
  packages/modules/Connectivity/nearby/tests/integration/privileged/Android.bp
ls packages/modules/AdServices/adservices/tests/cts/Android.bp \
  packages/modules/AdServices/adservices/libraries/collectors-helper/tests/Android.bp \
  packages/modules/Connectivity/nearby/tests/integration/privileged/Android.bp 2>&1 || true

# 12) Run #13: analysis failed on 4 more undefined-module errors:
#       packages/modules/NpuManager/tests/cts/Android.bp:50
#         "CtsNpuManagerTestCases" depends on undefined "cts_defaults"
#       frameworks/libs/systemui/mechanics/tests/Android.bp:20 and
#       frameworks/libs/systemui/mechanics/compose/tests/Android.bp:20
#         depend on undefined "test_suite_robolectric_base_defaults"
#       packages/modules/AdServices/adservices/libraries/collectors-helper/adservices/Android.bp:5
#         "adservices-collectors-helper" depends on undefined
#         "adservices_collectors_helper_defaults"
#     cts_defaults / test_suite_robolectric_base_defaults are defined in
#     the cts/test/platform_testing trees the slim step deletes, and the
#     collectors-helper defaults was defined in the tests/Android.bp that
#     section 11 deleted. Drop the three test Android.bp files, strip the
#     now-dangling defaults reference from the collectors-helper library,
#     then generically drop any other test-only Android.bp that references
#     an undefined defaults/libs module and defines nothing used elsewhere,
#     so the next soong pass does not fail on the next batch of the same.
echo "=== Section 12: drop more test modules with undefined deps ==="
rm -f packages/modules/NpuManager/tests/cts/Android.bp \
  frameworks/libs/systemui/mechanics/tests/Android.bp \
  frameworks/libs/systemui/mechanics/compose/tests/Android.bp
CH_BP=packages/modules/AdServices/adservices/libraries/collectors-helper/adservices/Android.bp
if [ -f "$CH_BP" ] && grep -q 'adservices_collectors_helper_defaults' "$CH_BP"; then
  grep -n -B2 -A2 'adservices_collectors_helper_defaults' "$CH_BP" || true
  sed -i '/adservices_collectors_helper_defaults/d' "$CH_BP"
  echo "Stripped dangling defaults from $CH_BP:"
  cat "$CH_BP"
fi
python3 - <<'PYEOF12' || echo "Section 12 generic scan failed; continuing"
import os, re
REF_RE = re.compile(r'\b(defaults|libs|static_libs|header_libs|shared_libs)\s*:\s*\[(.*?)\]', re.S)
NAME_RE = re.compile(r'\bname\s*:\s*"([^"]+)"')
QUOTED_RE = re.compile(r'"([^"]+)"')
TEST_MARKERS = ('/tests/', '/test/', '/cts/', '/mts/', '/javatests/')
for round_no in range(3):
    bp_files = []
    for root, dirs, files in os.walk('.'):
        dirs[:] = [d for d in dirs if d not in ('.repo', '.git', 'out')]
        if 'Android.bp' in files:
            bp_files.append(os.path.join(root, 'Android.bp'))
    texts = {}
    defined = set()
    for path in bp_files:
        try:
            texts[path] = open(path, errors='ignore').read()
        except OSError:
            texts[path] = ''
        defined.update(NAME_RE.findall(texts[path]))
    # Names referenced by non-test files must not lose their definition.
    used_by_non_test = set()
    for path, text in texts.items():
        if not any(m in path for m in TEST_MARKERS):
            used_by_non_test.update(QUOTED_RE.findall(text))
    removed = []
    for path, text in texts.items():
        if not any(m in path for m in TEST_MARKERS):
            continue
        refs = []
        for _kind, body in REF_RE.findall(text):
            refs.extend(QUOTED_RE.findall(body))
        undefined = [r for r in refs if r not in defined]
        if not undefined:
            continue
        # Package roots / namespaces are referenced implicitly (by HIDL/AIDL
        # package name or namespace path), never as a quoted module name, so
        # the used_by_non_test check cannot see them. Run #14: this scan
        # dropped the Android.bp files defining hidl_package_root
        # "hidl.test" / "hidl2aidl.test" and soong then failed analysis on
        # every HIDL test interface under system/tools/hidl/. So when such a
        # file must go, keep only its package-root / namespace blocks (they
        # have no module deps) and drop the rest of the file.
        if '_package_root' in text or 'soong_namespace' in text:
            blocks = re.findall(
                r'\w+_package_root\s*\{[^{}]*\}|soong_namespace\s*\{[^{}]*\}',
                text)
            if blocks:
                print(f"Trimming {path} to package-root/namespace blocks only; undefined refs {undefined}")
                with open(path, 'w') as f:
                    f.write('// Trimmed by apply-patches.sh section 12: kept only\n')
                    f.write('// package-root/namespace definitions.\n')
                    f.write('\n\n'.join(blocks) + '\n')
                removed.append(path)
                continue
            print(f"Keeping {path}: defines a package root / namespace; undefined refs {undefined}")
            continue
        own_names = NAME_RE.findall(text)
        if any(n in used_by_non_test for n in own_names):
            print(f"Keeping {path}: defines {own_names} used by non-test files; undefined refs {undefined}")
            continue
        print(f"Dropping test file {path}: undefined refs {undefined}")
        os.remove(path)
        removed.append(path)
    print(f"Section 12 scan round {round_no + 1}: dropped {len(removed)} test Android.bp files")
    if not removed:
        break
PYEOF12
ls packages/modules/NpuManager/tests/cts/Android.bp \
  frameworks/libs/systemui/mechanics/tests/Android.bp \
  frameworks/libs/systemui/mechanics/compose/tests/Android.bp 2>&1 || true

# 13) Run #14: Build step failed in soong Android.bp analysis (never reached
#     compilation) with "Cannot find package root specification" for package
#     roots 'hidl2aidl.test' and 'hidl.test', from the HIDL test interfaces
#     under system/tools/hidl/hidl2aidl/test/ and system/tools/hidl/test/.
#     Section 12's generic scan had dropped the Android.bp files defining
#     those hidl_package_root blocks (package roots are referenced implicitly
#     by package name, so the scan's used-by-non-test check could not see
#     them). Section 12 now trims such files to their package-root blocks
#     instead of deleting them; as a safety net, recreate either root at its
#     test directory if it is still missing anywhere in the tree.
echo "=== Section 13: ensure HIDL test package roots exist ==="
ensure_hidl_root() {
  local root_name="$1" root_dir="$2"
  if grep -rq --include='Android.bp' --exclude-dir=out \
       "\"$root_name\"" . 2>/dev/null; then
    echo "hidl_package_root $root_name already defined:"
    grep -rl --include='Android.bp' --exclude-dir=out \
      "\"$root_name\"" . 2>/dev/null | head -n 5 || true
  else
    echo "hidl_package_root $root_name MISSING - recreating in $root_dir/Android.bp"
    mkdir -p "$root_dir"
    cat >> "$root_dir/Android.bp" <<BP_EOF

// Recreated by apply-patches.sh section 13 (run #14 fix).
hidl_package_root {
    name: "$root_name",
    use_current: true,
}
BP_EOF
    cat "$root_dir/Android.bp"
  fi
}
ensure_hidl_root "hidl.test" "system/tools/hidl/test"
ensure_hidl_root "hidl2aidl.test" "system/tools/hidl/hidl2aidl/test"

# 14) Run #15: HIDL package-root errors gone (section 13 worked); soong
#     analysis then failed on 4 undefined-module errors, all defaults from
#     trees the slim step deletes (tools/tradefederation) or section 8 drops
#     (external/rust/pica):
#       tools/loganalysis/Android.bp:19
#         "loganalysis" depends on undefined "tradefed_defaults"
#       tools/loganalysis/javatests/Android.bp:20
#         "loganalysis-tests" depends on undefined "tradefed_defaults"
#       packages/modules/AdServices/adservices/libraries/device-collectors/Android.bp:5
#         "adservices-device-collectors-lib" depends on undefined
#         "tradefed_errorprone_defaults"
#       packages/modules/Nfc/libnfc-nci/tools/casimir/Android.bp:19
#         "casimir_nci_packets_rust_gen" depends on undefined
#         "pdl_rust_generator_defaults"
#     Section 12's generic scan missed these because none of the paths match
#     its test markers (javatests is now added above). loganalysis and the
#     casimir rust generator are host/test tools a vanilla ROM does not
#     need, so drop their Android.bp files. adservices-device-collectors-lib
#     is a real library, so only strip its dangling errorprone defaults
#     reference, as section 12 did for collectors-helper.
echo "=== Section 14: drop tool modules with undefined defaults ==="
rm -f tools/loganalysis/Android.bp \
  tools/loganalysis/javatests/Android.bp \
  packages/modules/Nfc/libnfc-nci/tools/casimir/Android.bp
DC_BP=packages/modules/AdServices/adservices/libraries/device-collectors/Android.bp
if [ -f "$DC_BP" ] && grep -q 'tradefed_errorprone_defaults' "$DC_BP"; then
  grep -n -B2 -A2 'tradefed_errorprone_defaults' "$DC_BP" || true
  sed -i '/tradefed_errorprone_defaults/d' "$DC_BP"
  echo "Stripped dangling defaults from $DC_BP:"
  cat "$DC_BP"
fi
ls tools/loganalysis/Android.bp \
  tools/loganalysis/javatests/Android.bp \
  packages/modules/Nfc/libnfc-nci/tools/casimir/Android.bp 2>&1 || true

# 15) Run #16: Build step again failed fast in soong Android.bp analysis
#     (93s, never reached compilation) - the same class of error as runs
#     #11-#15: undefined-module references to defaults/libs defined in
#     trees the slim step deletes (cts, test, platform_testing,
#     tools/tradefederation, art/test, ...) or earlier sections drop.
#     Soong reports only the first batch each run, so fixing named files
#     one run at a time is whack-a-mole. Generalize section 12's scan to
#     the whole tree instead:
#       - Any Android.bp referencing an undefined "defaults" module: strip
#         just that name from its defaults list. Defaults only contribute
#         build flags (errorprone, tradefed, test-suite settings); a real
#         library keeps building without them, as sections 12/14 already
#         did by hand for collectors-helper / device-collectors.
#       - Test/tool Android.bp files (tests/test/cts/mts/javatests/tools/
#         benchmark/fuzz paths) referencing any other undefined module
#         (libs, deps, required, ...): drop the file, unless it defines a
#         name used by a non-test/tool file; package-root/namespace files
#         are trimmed to those blocks only (run #14 lesson).
#     Iterate, since dropping a file can orphan further references.
echo "=== Section 15: generic undefined-module scan (whole tree) ==="
python3 - <<'PYEOF15' || echo "Section 15 generic scan failed; continuing"
import os, re
DEFAULTS_RE = re.compile(r'\bdefaults\s*:\s*\[(.*?)\]', re.S)
REF_RE = re.compile(
    r'\b(libs|static_libs|header_libs|shared_libs|whole_static_libs|'
    r'export_header_lib_headers|export_shared_lib_headers|'
    r'export_static_lib_headers|runtime_libs|jni_libs|required|deps)'
    r'\s*:\s*\[(.*?)\]', re.S)
NAME_RE = re.compile(r'\bname\s*:\s*"([^"]+)"')
QUOTED_RE = re.compile(r'"([^"]+)"')
DROP_MARKERS = ('/tests/', '/test/', '/cts/', '/mts/', '/javatests/',
                '/tools/', 'benchmark', '/fuzz')

def is_module_ref(ref):
    # Skip local ":module" refs, paths, and config-like strings.
    return bool(ref) and ':' not in ref and '/' not in ref \
        and not ref.endswith(('.bp', '.mk', '.so', '.jar', '.aar'))

for round_no in range(4):
    bp_files = []
    for root, dirs, files in os.walk('.'):
        dirs[:] = [d for d in dirs if d not in ('.repo', '.git', 'out')]
        if 'Android.bp' in files:
            bp_files.append(os.path.join(root, 'Android.bp'))
    texts, defined = {}, set()
    for path in bp_files:
        try:
            texts[path] = open(path, errors='ignore').read()
        except OSError:
            texts[path] = ''
        defined.update(NAME_RE.findall(texts[path]))
    used_by_essential = set()
    for path, text in texts.items():
        if not any(m in path for m in DROP_MARKERS):
            used_by_essential.update(QUOTED_RE.findall(text))
    changed = []
    for path, text in texts.items():
        droppable = any(m in path for m in DROP_MARKERS)
        # 1) Strip undefined defaults references anywhere in the tree.
        undef_defaults = []
        for body in DEFAULTS_RE.findall(text):
            undef_defaults += [r for r in QUOTED_RE.findall(body)
                               if is_module_ref(r) and r not in defined]
        if undef_defaults:
            new_text = text
            for name in set(undef_defaults):
                new_text = re.sub(r'"%s"\s*,\s*' % re.escape(name), '',
                                  new_text)
                new_text = re.sub(r',\s*"%s"' % re.escape(name), '',
                                  new_text)
                new_text = re.sub(r'"%s"' % re.escape(name), '', new_text)
            if new_text != text:
                print(f"Stripping undefined defaults {sorted(set(undef_defaults))} from {path}")
                with open(path, 'w') as f:
                    f.write(new_text)
                texts[path] = text = new_text
                changed.append(path)
        # 2) Drop/trim test/tool files with other undefined module refs.
        if not droppable:
            continue
        refs = []
        for _kind, body in REF_RE.findall(text):
            refs += [r for r in QUOTED_RE.findall(body) if is_module_ref(r)]
        undefined = [r for r in refs if r not in defined]
        if not undefined:
            continue
        if '_package_root' in text or 'soong_namespace' in text:
            blocks = re.findall(
                r'\w+_package_root\s*\{[^{}]*\}|soong_namespace\s*\{[^{}]*\}',
                text)
            if blocks:
                print(f"Trimming {path} to package-root/namespace blocks only; undefined refs {undefined}")
                with open(path, 'w') as f:
                    f.write('// Trimmed by apply-patches.sh section 15: kept only\n')
                    f.write('// package-root/namespace definitions.\n')
                    f.write('\n\n'.join(blocks) + '\n')
                changed.append(path)
                continue
            print(f"Keeping {path}: defines a package root / namespace; undefined refs {undefined}")
            continue
        own_names = NAME_RE.findall(text)
        if any(n in used_by_essential for n in own_names):
            print(f"Keeping {path}: defines {own_names} used by essential files; undefined refs {undefined}")
            continue
        print(f"Dropping test/tool file {path}: undefined refs {undefined}")
        os.remove(path)
        changed.append(path)
    print(f"Section 15 scan round {round_no + 1}: changed {len(changed)} files")
    if not changed:
        break
PYEOF15

# 16) Run #17: soong analysis failed on tools/netsim/proto/Android.bp
#     (lines 1/10/23): depends on undefined module "tools_netsim_license".
#     That license module lives in a tree the slim step deletes, and
#     section 15's scan did not cover license references. License entries
#     are metadata only, so strip undefined names from licenses /
#     default_applicable_licenses lists anywhere in the
#     tree (same idea as stripping undefined defaults in section 15).
#     netsim is a host emulator tool a vanilla ROM does not need, so also
#     drop tools/netsim Android.bp files, unless one defines a name used
#     by a non-test/tool file; package-root/namespace files are trimmed
#     to those blocks only (run #14 lesson). Iterate like section 15,
#     since dropping a file can orphan further references.
echo "=== Section 16: strip undefined license refs, drop netsim ==="
python3 - <<'PYEOF16' || echo "Section 16 license scan failed; continuing"
import os, re
LICENSE_RE = re.compile(
    r'\b(licenses|default_applicable_licenses)'
    r'\s*:\s*\[(.*?)\]', re.S)
NAME_RE = re.compile(r'\bname\s*:\s*"([^"]+)"')
QUOTED_RE = re.compile(r'"([^"]+)"')
DROP_MARKERS = ('/tests/', '/test/', '/cts/', '/mts/', '/javatests/',
                '/tools/', 'benchmark', '/fuzz')

def is_module_ref(ref):
    return bool(ref) and ':' not in ref and '/' not in ref \
        and not ref.endswith(('.bp', '.mk', '.so', '.jar', '.aar'))

for round_no in range(4):
    bp_files = []
    for root, dirs, files in os.walk('.'):
        dirs[:] = [d for d in dirs if d not in ('.repo', '.git', 'out')]
        if 'Android.bp' in files:
            bp_files.append(os.path.join(root, 'Android.bp'))
    texts, defined = {}, set()
    for path in bp_files:
        try:
            texts[path] = open(path, errors='ignore').read()
        except OSError:
            texts[path] = ''
        defined.update(NAME_RE.findall(texts[path]))
    used_by_essential = set()
    for path, text in texts.items():
        if not any(m in path for m in DROP_MARKERS):
            used_by_essential.update(QUOTED_RE.findall(text))
    changed = []
    for path, text in texts.items():
        # 1) Strip undefined license references anywhere in the tree.
        undef_licenses = []
        for _kind, body in LICENSE_RE.findall(text):
            undef_licenses += [r for r in QUOTED_RE.findall(body)
                               if is_module_ref(r) and r not in defined]
        if undef_licenses:
            new_text = text
            for name in set(undef_licenses):
                new_text = re.sub(r'"%s"\s*,\s*' % re.escape(name), '',
                                  new_text)
                new_text = re.sub(r',\s*"%s"' % re.escape(name), '',
                                  new_text)
                new_text = re.sub(r'"%s"' % re.escape(name), '', new_text)
            if new_text != text:
                print(f"Stripping undefined licenses {sorted(set(undef_licenses))} from {path}")
                with open(path, 'w') as f:
                    f.write(new_text)
                texts[path] = text = new_text
                changed.append(path)
        # 2) Drop/trim netsim host-tool files (not needed for the ROM).
        if '/tools/netsim/' not in path and not path.startswith('./tools/netsim/'):
            continue
        if '_package_root' in text or 'soong_namespace' in text:
            blocks = re.findall(
                r'\w+_package_root\s*\{[^{}]*\}|soong_namespace\s*\{[^{}]*\}',
                text)
            rest = text
            for b in blocks:
                rest = rest.replace(b, '')
            rest = re.sub(r'//.*', '', rest).strip()
            if blocks and rest:
                print(f"Trimming {path} to package-root/namespace blocks only")
                with open(path, 'w') as f:
                    f.write('// Trimmed by apply-patches.sh section 16: kept only\n')
                    f.write('// package-root/namespace definitions.\n')
                    f.write('\n\n'.join(blocks) + '\n')
                changed.append(path)
                continue
            if blocks:
                continue  # already trimmed to package-root/namespace only
            print(f"Keeping {path}: defines a package root / namespace")
            continue
        own_names = NAME_RE.findall(text)
        if any(n in used_by_essential for n in own_names):
            print(f"Keeping {path}: defines {own_names} used by essential files")
            continue
        print(f"Dropping netsim host-tool file {path}")
        os.remove(path)
        changed.append(path)
    print(f"Section 16 scan round {round_no + 1}: changed {len(changed)} files")
    if not changed:
        break
PYEOF16

# 17) Run #18: soong panicked in licensesPropertyGatherer for module
#     "fuzzer_bindings_test": "Fuzzer doesn't exist:
#     vold_native_service_fuzzer" (system/sepolicy validate_bindings.go
#     addFuzzerConfigDeps). The sepolicy fuzzer_bindings_test module lists
#     fuzzer modules by name; some live in trees the slim step deletes,
#     and unlike undefined defaults/licenses (sections 15/16) this is a
#     hard panic during analysis, not a clean undefined-module error.
#     Generic fix: scan every Android.bp for fuzzer test modules
#     (fuzzer_bindings_test and kin) whose fuzzers list names modules
#     not defined anywhere in the tree. Such test modules are not needed
#     for the ROM: remove the whole block, unless its name is referenced
#     from another file, in which case strip only the undefined entries
#     from its fuzzers list (keeping defined fuzzers). Also strip
#     undefined entries from any other fuzzers: [...] list in the tree.
#     Block removal preserves package-root/namespace blocks in the same
#     file (run #14 lesson). Iterate, since removing a module can orphan
#     further references.
echo "=== Section 17: neutralize fuzzer_bindings_test dangling fuzzers ==="
python3 - <<'PYEOF17' || echo "Section 17 fuzzer scan failed; continuing"
import os, re
NAME_RE = re.compile(r'\bname\s*:\s*"([^"]+)"')
QUOTED_RE = re.compile(r'"([^"]+)"')
FUZZERS_RE = re.compile(r'\bfuzzers\s*:\s*\[(.*?)\]', re.S)
# Module types that gather fuzzer configs by name (sepolicy bindings test
# and relatives). Match any type containing both 'fuzzer' and 'test'.
BLOCK_START_RE = re.compile(r'(?m)^([A-Za-z_][A-Za-z0-9_]*)\s*\{')

def is_module_ref(ref):
    return bool(ref) and ':' not in ref and '/' not in ref \
        and not ref.endswith(('.bp', '.mk', '.so', '.jar', '.aar'))

def find_blocks(text):
    """Yield (type, start, end, body) for top-level module blocks."""
    for m in BLOCK_START_RE.finditer(text):
        depth, i = 0, m.end() - 1
        in_str = False
        while i < len(text):
            c = text[i]
            if in_str:
                if c == '"':
                    in_str = False
            elif c == '"':
                in_str = True
            elif c == '{':
                depth += 1
            elif c == '}':
                depth -= 1
                if depth == 0:
                    yield m.group(1), m.start(), i + 1, text[m.end():i]
                    break
            i += 1

def strip_names(text, names):
    for name in names:
        text = re.sub(r'"%s"\s*,\s*' % re.escape(name), '', text)
        text = re.sub(r',\s*"%s"' % re.escape(name), '', text)
        text = re.sub(r'"%s"' % re.escape(name), '', text)
    return text

for round_no in range(4):
    bp_files = []
    for root, dirs, files in os.walk('.'):
        dirs[:] = [d for d in dirs if d not in ('.repo', '.git', 'out')]
        if 'Android.bp' in files:
            bp_files.append(os.path.join(root, 'Android.bp'))
    texts, defined = {}, set()
    for path in bp_files:
        try:
            texts[path] = open(path, errors='ignore').read()
        except OSError:
            texts[path] = ''
        defined.update(NAME_RE.findall(texts[path]))
    # Names quoted anywhere outside their own defining file.
    referenced_elsewhere = {}
    for path, text in texts.items():
        for ref in QUOTED_RE.findall(text):
            referenced_elsewhere.setdefault(ref, set()).add(path)
    # Also treat a mention in any .mk file (e.g. PRODUCT_PACKAGES) as a
    # reference, so such a module is stripped, not removed.
    mk_texts = {}
    for root, dirs, files in os.walk('.'):
        dirs[:] = [d for d in dirs if d not in ('.repo', '.git', 'out')]
        for fn in files:
            if fn.endswith('.mk'):
                p = os.path.join(root, fn)
                try:
                    mk_texts[p] = open(p, errors='ignore').read()
                except OSError:
                    pass
    changed = []
    for path, text in texts.items():
        new_text = text
        # 1) Fuzzer test modules listing undefined fuzzers: remove the
        #    block, or strip dangling entries if referenced elsewhere.
        for mtype, start, end, body in reversed(list(find_blocks(new_text))):
            if 'fuzzer' not in mtype or 'test' not in mtype:
                continue
            refs = []
            for list_body in FUZZERS_RE.findall(body):
                refs += [r for r in QUOTED_RE.findall(list_body)
                         if is_module_ref(r)]
            undefined = sorted({r for r in refs if r not in defined})
            if not undefined:
                continue
            name_m = NAME_RE.search(body)
            mod_name = name_m.group(1) if name_m else mtype
            others = referenced_elsewhere.get(mod_name, set()) - {path}
            others |= {p for p, t in mk_texts.items()
                       if re.search(r'\b%s\b' % re.escape(mod_name), t)}
            if others:
                block = strip_names(new_text[start:end], undefined)
                print(f"Stripping undefined fuzzers {undefined} from "
                      f"{mod_name} in {path} (referenced by {sorted(others)})")
                new_text = new_text[:start] + block + new_text[end:]
            else:
                print(f"Removing {mtype} \"{mod_name}\" from {path}: "
                      f"undefined fuzzers {undefined}")
                new_text = new_text[:start] + new_text[end:]
        # 2) Any remaining fuzzers: [...] list: strip undefined entries.
        dangling = []
        for list_body in FUZZERS_RE.findall(new_text):
            dangling += [r for r in QUOTED_RE.findall(list_body)
                         if is_module_ref(r) and r not in defined]
        if dangling:
            stripped = strip_names(new_text, sorted(set(dangling)))
            if stripped != new_text:
                print(f"Stripping undefined fuzzers {sorted(set(dangling))} "
                      f"from {path}")
                new_text = stripped
        if new_text != text:
            with open(path, 'w') as f:
                f.write(new_text)
            texts[path] = new_text
            changed.append(path)
    print(f"Section 17 scan round {round_no + 1}: changed {len(changed)} files")
    if not changed:
        break
PYEOF17

# 18) Run #20: same soong panic again, fuzzer_bindings_test:
#     "Fuzzer doesn't exist: nfc_service_fuzzer". Section 17 only acted
#     when a listed fuzzer name was not defined anywhere in the tree;
#     nfc_service_fuzzer apparently IS defined somewhere (so the scan
#     skipped it) yet soong still cannot resolve its fuzzer config
#     (namespace/visibility/variant mismatch). Stronger fix: remove
#     fuzzer_bindings_test (and kin: type containing 'fuzzer'+'test')
#     module blocks UNCONDITIONALLY everywhere -- it is a sepolicy
#     test-only module, the ROM does not need it. Also strip leftover
#     references to the removed module name from other lists, and strip
#     undefined entries from any remaining fuzzers: [...] lists.
#     Package-root/namespace blocks in the same file are preserved
#     (run #14 lesson). Iterate for orphans.
echo "=== Section 18: remove fuzzer_bindings_test unconditionally ==="
python3 - <<'PYEOF18' || echo "Section 18 fuzzer scan failed; continuing"
import os, re
NAME_RE = re.compile(r'\bname\s*:\s*"([^"]+)"')
QUOTED_RE = re.compile(r'"([^"]+)"')
FUZZERS_RE = re.compile(r'\bfuzzers\s*:\s*\[(.*?)\]', re.S)
BLOCK_START_RE = re.compile(r'(?m)^([A-Za-z_][A-Za-z0-9_]*)\s*\{')

def is_module_ref(ref):
    return bool(ref) and ':' not in ref and '/' not in ref \
        and not ref.endswith(('.bp', '.mk', '.so', '.jar', '.aar'))

def find_blocks(text):
    for m in BLOCK_START_RE.finditer(text):
        depth, i = 0, m.end() - 1
        in_str = False
        while i < len(text):
            c = text[i]
            if in_str:
                if c == '"':
                    in_str = False
            elif c == '"':
                in_str = True
            elif c == '{':
                depth += 1
            elif c == '}':
                depth -= 1
                if depth == 0:
                    yield m.group(1), m.start(), i + 1, text[m.end():i]
                    break
            i += 1

def strip_names(text, names):
    for name in names:
        text = re.sub(r'"%s"\s*,\s*' % re.escape(name), '', text)
        text = re.sub(r',\s*"%s"' % re.escape(name), '', text)
        text = re.sub(r'"%s"' % re.escape(name), '', text)
    return text

removed_names = set()
for round_no in range(4):
    bp_files = []
    for root, dirs, files in os.walk('.'):
        dirs[:] = [d for d in dirs if d not in ('.repo', '.git', 'out')]
        if 'Android.bp' in files:
            bp_files.append(os.path.join(root, 'Android.bp'))
    texts, defined = {}, set()
    for path in bp_files:
        try:
            texts[path] = open(path, errors='ignore').read()
        except OSError:
            texts[path] = ''
        defined.update(NAME_RE.findall(texts[path]))
    changed = []
    for path, text in texts.items():
        new_text = text
        # 1) Remove fuzzer test module blocks unconditionally.
        for mtype, start, end, body in reversed(list(find_blocks(new_text))):
            name_m = NAME_RE.search(body)
            mod_name = name_m.group(1) if name_m else ''
            if ('fuzzer' in mtype and 'test' in mtype) \
                    or mod_name == 'fuzzer_bindings_test':
                print(f"Removing {mtype} \"{mod_name}\" from {path} "
                      f"(unconditional, test-only)")
                if mod_name:
                    removed_names.add(mod_name)
                new_text = new_text[:start] + new_text[end:]
        # 2) Strip references to removed modules from remaining lists
        #    (but never touch a name: definition line).
        for name in sorted(removed_names):
            if f'"{name}"' in new_text:
                lines = []
                for line in new_text.split('\n'):
                    if re.search(r'\bname\s*:\s*"%s"' % re.escape(name), line):
                        lines.append(line)
                    else:
                        lines.append(strip_names(line, [name]))
                stripped = '\n'.join(lines)
                if stripped != new_text:
                    print(f"Stripping reference to removed \"{name}\" "
                          f"from {path}")
                    new_text = stripped
        # 3) Strip undefined entries from any fuzzers: [...] list.
        dangling = []
        for list_body in FUZZERS_RE.findall(new_text):
            dangling += [r for r in QUOTED_RE.findall(list_body)
                         if is_module_ref(r) and r not in defined]
        if dangling:
            stripped = strip_names(new_text, sorted(set(dangling)))
            if stripped != new_text:
                print(f"Stripping undefined fuzzers "
                      f"{sorted(set(dangling))} from {path}")
                new_text = stripped
        if new_text != text:
            with open(path, 'w') as f:
                f.write(new_text)
            texts[path] = new_text
            changed.append(path)
    print(f"Section 18 scan round {round_no + 1}: "
          f"changed {len(changed)} files")
    if not changed:
        break
PYEOF18

# --- Section 19: align AOSPA qcom HIDL interface partition to vendor ---
#     Run #21: soong partition mismatch for
#     vendor/aospa/interfaces/qcom/fm/1.0/Android.bp module
#     vendor.qti.hardware.fm@1.0: partition system_ext != vendor
#     (prebuilt). The crDroid vendor prebuilts live on vendor, while
#     AOSPA's qcom hidl_interface modules declare
#     system_ext_specific: true. Align them to vendor (least-breaking:
#     matches prebuilt). Applied generically to all hidl_interface
#     blocks under vendor/aospa/interfaces (fm, perf, btconfigstore,
#     cryptfshw, capabilityconfigstore, bluetooth_audio share the
#     pattern and would fail one run at a time otherwise).
echo "=== Section 19: align aospa qcom hidl interfaces to vendor ==="
python3 - <<'PYEOF19' || echo "Section 19 partition scan failed; continuing"
import os, re

ROOT = "vendor/aospa/interfaces"
changed = []
if os.path.isdir(ROOT):
    for dirpath, _dirs, files in os.walk(ROOT):
        if "Android.bp" not in files:
            continue
        path = os.path.join(dirpath, "Android.bp")
        with open(path) as f:
            text = f.read()
        # Only inside hidl_interface { ... } blocks (brace-matched).
        out = []
        i = 0
        new_text = text
        for m in re.finditer(r'hidl_interface\s*\{', text):
            depth = 0
            j = m.end() - 1
            while j < len(text):
                if text[j] == '{':
                    depth += 1
                elif text[j] == '}':
                    depth -= 1
                    if depth == 0:
                        break
                j += 1
            block = text[m.start():j + 1]
            fixed = block.replace("system_ext_specific: true,",
                                  "vendor: true,")
            if fixed != block:
                new_text = new_text.replace(block, fixed, 1)
                name = re.search(r'name:\s*"([^"]+)"', block)
                print(f"Section 19: {path} "
                      f"{name.group(1) if name else '?'} "
                      f"system_ext_specific -> vendor")
        if new_text != text:
            with open(path, 'w') as f:
                f.write(new_text)
            changed.append(path)
print(f"Section 19 scan: changed {len(changed)} files")
PYEOF19

# --- Section 20: drop vendor_available/product_available on vendor HIDL interfaces ---
#     Run #22: soong rejected vendor/aospa/interfaces/qcom/fm/1.0
#     vendor.qti.hardware.fm@1.0: "vendor_available: doesn't make sense
#     at the same time as vendor: true". Section 19 aligned these
#     hidl_interface blocks to vendor but left the *_available flags.
#     Strip them from any hidl_interface block that is vendor (or
#     soc/device specific), generically across vendor/aospa/interfaces
#     so perf/btconfigstore/etc. do not fail one run at a time.
echo "=== Section 20: drop *_available on vendor hidl interfaces ==="
python3 - <<'PYEOF20' || echo "Section 20 scan failed; continuing"
import os, re

ROOT = "vendor/aospa/interfaces"
changed = []
if os.path.isdir(ROOT):
    for dirpath, _dirs, files in os.walk(ROOT):
        if "Android.bp" not in files:
            continue
        path = os.path.join(dirpath, "Android.bp")
        with open(path) as f:
            text = f.read()
        new_text = text
        for m in re.finditer(r'hidl_interface\s*\{', text):
            depth = 0
            j = m.end() - 1
            while j < len(text):
                if text[j] == '{':
                    depth += 1
                elif text[j] == '}':
                    depth -= 1
                    if depth == 0:
                        break
                j += 1
            block = text[m.start():j + 1]
            fixed = block
            if re.search(r'\b(vendor|soc_specific|device_specific):\s*true,', fixed):
                fixed = re.sub(r'(?m)^[ \t]*(vendor_available|product_available):[ \t]*true,[ \t]*\n', '', fixed)
            if fixed != block:
                new_text = new_text.replace(block, fixed, 1)
                name = re.search(r'name:\s*"([^"]+)"', block)
                print(f"Section 20: {path} "
                      f"{name.group(1) if name else '?'} "
                      f"dropped *_available flags")
        if new_text != text:
            with open(path, 'w') as f:
                f.write(new_text)
            changed.append(path)
print(f"Section 20 scan: changed {len(changed)} files")
PYEOF20

# --- Section 21: explicitly disable *_available on vendor HIDL interfaces ---
#     Run #23: soong rejected vendor/aospa/interfaces/qcom/perf/2.3
#     vendor.qti.hardware.perf@2.3 with BOTH "vendor_available: doesn't
#     make sense at the same time as vendor: true" and "product_available:
#     cannot provide product variant from a vendor module". Those flags
#     are NOT in the Android.bp files (checked upstream: only
#     system_ext_specific, which section 19 rewrites to vendor) - the
#     hidl_interface module type injects vendor_available/product_available
#     defaults, so section 20's strip-the-lines approach was a no-op and
#     soong just reported a different module (fm in #22, perf@2.3 in #23).
#     Override the injected defaults explicitly with false on every
#     vendor hidl_interface under vendor/aospa/interfaces.
echo "=== Section 21: vendor_available/product_available false on vendor hidl interfaces ==="
python3 - <<'PYEOF21' || echo "Section 21 scan failed; continuing"
import os, re

ROOT = "vendor/aospa/interfaces"
changed = []
if os.path.isdir(ROOT):
    for dirpath, _dirs, files in os.walk(ROOT):
        if "Android.bp" not in files:
            continue
        path = os.path.join(dirpath, "Android.bp")
        with open(path) as f:
            text = f.read()
        new_text = text
        for m in re.finditer(r'hidl_interface\s*\{', text):
            depth = 0
            j = m.end() - 1
            while j < len(text):
                if text[j] == '{':
                    depth += 1
                elif text[j] == '}':
                    depth -= 1
                    if depth == 0:
                        break
                j += 1
            block = text[m.start():j + 1]
            fixed = block
            if re.search(r'\b(vendor|soc_specific|device_specific|proprietary):\s*true,', fixed):
                # Normalize any existing true flags to false, then add
                # whichever flag is still missing right after vendor line.
                fixed = re.sub(r'(?m)^([ \t]*)(vendor_available|product_available):[ \t]*true,',
                               r'\1\2: false,', fixed)
                for flag in ("vendor_available", "product_available"):
                    if not re.search(r'\b' + flag + r':', fixed):
                        fixed = re.sub(r'(?m)^([ \t]*)(vendor|soc_specific|device_specific|proprietary):[ \t]*true,\n',
                                       r'\1\2: true,\n\1' + flag + ': false,\n',
                                       fixed, count=1)
            if fixed != block:
                new_text = new_text.replace(block, fixed, 1)
                name = re.search(r'name:\s*"([^"]+)"', block)
                print(f"Section 21: {path} "
                      f"{name.group(1) if name else '?'} "
                      f"vendor_available/product_available -> false")
        if new_text != text:
            with open(path, 'w') as f:
                f.write(new_text)
            changed.append(path)
print(f"Section 21 scan: changed {len(changed)} files")
PYEOF21
