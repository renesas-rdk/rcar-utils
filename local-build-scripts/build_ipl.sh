#!/bin/bash
#
# Assemble the IPL burning package for the Sparrow Hawk: flash.bin (U-Boot SPL
# and U-Boot proper, built by build_uboot.sh) plus the flash writer, the PCIe
# firmware, the licences and the tools that write them to the board's QSPI
# flash over the serial console, on Linux or Windows.
#
# Build only: nothing is written to the board.
#
set -uo pipefail

source ./config.ini
source ./common.sh

# PLAT overrides PLATFORM, as in main_build.sh
if [ -n "${PLATFORM:-}" ] && [ -n "${PLAT:-}" ]; then
	PLATFORM="$PLAT"
fi

IPL_DIR="$(pwd)/ipl"
# ipl_burning.json writes rcar_gen4_pcie.bin at this QSPI offset, and U-Boot
# reads it back from there. A larger flash.bin would overwrite the firmware.
PCIE_FW_FLASH_OFFSET=$((0x300000))
UBOOT_PV="${UBOOT_PV:-v2026.10+git}"

die() {
	echo "Error: $*"
	exit 1
}

# Only the Sparrow Hawk has a burning package.
check_platform() {
	if [ "${PLATFORM}" != "RCAR-V4H-SH" ]; then
		die "the ipl target is only supported for PLATFORM=RCAR-V4H-SH (current ${PLATFORM})."
	fi
}

# The package step needs unzip for the embedded Windows Python.
check_tools() {
	command -v unzip >/dev/null 2>&1 || die "'unzip' not found. Run: sudo apt-get install -y unzip"
}

# Refuse a flash.bin that would overlap the PCIe firmware in QSPI.
check_flash_size() {
	local flash="$1" size

	[ -f "${flash}" ] || die "${flash} was not produced."
	size="$(stat -c%s "${flash}")"
	if [ "${size}" -gt "${PCIE_FW_FLASH_OFFSET}" ]; then
		die "flash.bin is ${size} bytes and would overwrite the PCIe firmware at QSPI offset $(printf '0x%x' "${PCIE_FW_FLASH_OFFSET}")."
	fi
}

# Copy the tools, flash.bin, firmware, licences and embedded Python to IPL_OUTPUT_DIR.
mk_package() {
	local out="${IPL_OUTPUT_DIR}" f fw lic py pip

	echo '|============================================|'
	echo '|          Install the IPL package           |'
	echo '|============================================|'
	fw="$(fetch_file "${PCIE_FW_URL}" "${PCIE_FW_SHA256}" "rcar_gen4_pcie.bin")" || exit 1
	lic="$(fetch_file "${PCIE_FW_LIC_URL}" "${PCIE_FW_LIC_SHA256}" "LICENCE.r8a779g_pcie_phy")" || exit 1
	py="$(fetch_file "${PYTHON_EMBED_URL}" "${PYTHON_EMBED_SHA256}" "$(basename "${PYTHON_EMBED_URL}")")" || exit 1
	pip="$(fetch_file "${GET_PIP_URL}" "${GET_PIP_SHA256}" "get-pip.py")" || exit 1

	install -d "${out}/License/u-boot_licenses" "${out}/python-embed-amd64" || die "cannot create ${out}"

	for f in "${IPL_DIR}"/burning/*; do
		install -m 644 "${f}" "${out}/" || die "cannot install ${f}"
	done
	chmod 755 "${out}/run.sh"
	install -m 644 "${UBOOT_OUTPUT_DIR}/flash.bin" "${out}/" || die "cannot install flash.bin"
	install -m 644 "${fw}" "${out}/rcar_gen4_pcie.bin" || die "cannot install the PCIe firmware"

	install -m 644 "${IPL_DIR}/License/LICENSE.MIT" "${IPL_DIR}/License/LICENSE.BSD-3-Clause" "${out}/License/"
	install -m 644 "${lic}" "${out}/License/LICENCE.r8a779g_pcie_phy"
	install -m 644 "${UBOOT_SRC_DIR}/Licenses/README" "${out}/License/u-boot_licenses/"
	install -m 644 "${IPL_DIR}/License/generic_GPL-2.0-or-later" "${out}/License/u-boot_licenses/"
	printf 'LICENSE: GPL-2.0-or-later\nPR: r0\nPV: %s\n' "${UBOOT_PV}" > "${out}/License/u-boot_licenses/recipeinfo"

	# run.bat needs the embedded Python on Windows, and pip to install pyserial
	# into it, which is what "import site" enables.
	unzip -qo "${py}" -d "${out}/python-embed-amd64" || die "cannot unpack ${py}"
	sed -i -e 's/.*import site/import site/' "${out}"/python-embed-amd64/*._pth
	install -m 644 "${pip}" "${out}/python-embed-amd64/get-pip.py"

	echo ""
	ls -l "${out}/flash.bin" "${out}/rcar_gen4_pcie.bin"
	echo "IPL package: ${out}"
}

# Build U-Boot with build_uboot.sh, then assemble the package.
mk_build() {
	check_tools
	./build_uboot.sh all || exit 1
	check_flash_size "${UBOOT_OUTPUT_DIR}/flash.bin"
	mk_package
}

# Remove the package only; "uboot clean" cleans the U-Boot build.
mk_clean() {
	if [ -d "${IPL_OUTPUT_DIR}" ]; then
		echo "Removing ${IPL_OUTPUT_DIR}"
		rm -rf "${IPL_OUTPUT_DIR:?}"
	fi
}

main() {
	local cmd="${1:-all}"

	check_platform
	echo "Starting the IPL package build '${cmd}' (PLATFORM=${PLATFORM})"
	echo "Output directory: ${IPL_OUTPUT_DIR}"

	case "${cmd}" in
		'all'|'image')
			mk_build
			;;
		'clean')
			mk_clean
			;;
		*)
			show_help
			;;
	esac
}

main "$@"
exit 0
