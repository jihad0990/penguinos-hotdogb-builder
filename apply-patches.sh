#!/usr/bin/env bash
# Run from the PenguinOS source root AFTER `repo sync`.
# Adapts the crDroid/Lineage hotdogb trees to PenguinOS (AOSPA) product naming.
set -euo pipefail

# 1) PenguinOS vendor/aospa already ships products/oneplus7t/aospa_oneplus7t.mk
#    which inherits device/oneplus/oneplus7t/device.mk (old AOSPA naming).
#    Point it at the modern hotdogb tree instead.
sed -i 's|device/oneplus/oneplus7t/device.mk|device/oneplus/hotdogb/device.mk|' \
  vendor/aospa/products/oneplus7t/aospa_oneplus7t.mk
sed -i 's|PRODUCT_DEVICE := oneplus7t|PRODUCT_DEVICE := hotdogb|' \
  vendor/aospa/products/oneplus7t/aospa_oneplus7t.mk

# 2) BoardConfig.mk optionally includes vendor/lineage reserved-size config;
#    it is already `-include` (optional), so no change needed.

# 3) The common tree references Lineage HAL services
#    (vendor.lineage.health / livedisplay / touch, power-libperfmgr).
#    Those come from hardware/oplus + hardware/lineage/interfaces
#    added in the local manifest. If soong complains about missing
#    modules, check those two trees first.

echo "Patches applied. Now build with:"
echo "  ./rom-build.sh oneplus7t -g    # GMS build"
echo "  ./rom-build.sh oneplus7t -l    # vanilla build"
