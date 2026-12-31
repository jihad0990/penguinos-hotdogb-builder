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

# Drop .git dirs from any fallback clones to save disk for out/.
find device/oneplus vendor/oneplus hardware/qcom-caf hardware/oplus \
     hardware/oneplus kernel/oneplus device/lineage hardware/lineage \
     packages/apps/LunarisDolby -maxdepth 3 -name .git -type d \
     -exec rm -rf {} + 2>/dev/null || true

echo "Patches applied. Key files:"
ls -l device/oneplus/hotdogb/lineage_hotdogb.mk \
      device/oneplus/hotdogb/device.mk \
      hardware/qcom-caf/common/common.mk
df -h / | tail -n 1
echo "Now build with:"
echo "  ./rom-build.sh oneplus7t -g    # GMS build"
echo "  ./rom-build.sh oneplus7t -l    # vanilla build"
