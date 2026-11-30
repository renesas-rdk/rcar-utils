#!/bin/bash
#
# Build the out-of-tree kernel modules the Yocto rcar-image-adas ships for
# X5H Ironhide: cmemdrv (contiguous memory) and pvrsrvkm (PowerVR GPU), plus
# the matching GPU user-space binaries. Sources and revisions follow
# meta-renesas/meta-rcar-gen5 (SDK v4.39.0): kernel-module-cmemdrv_0.1.bb,
# kernel-module-gles.bb, gles-user-module.bb. qos is not built: the Yocto
# image does not include it.
#
set -uo pipefail

source ./config.ini
source ./common.sh

if [ -n "${PLATFORM:-}" ] && [ -n "${PLAT:-}" ]; then
	PLATFORM="$PLAT"
fi

if [ "${PLATFORM}" != "RCAR-X5H-IRONHIDE" ]; then
	echo "Error: the ext-modules target is only supported for PLATFORM=RCAR-X5H-IRONHIDE"
	echo "       (current PLATFORM=${PLATFORM})."
	exit 1
fi

ensure_kernel_dir || exit 1

# EXT_MODULES_SRC_DIR and GLES_USER_OUTPUT_DIR come from common.sh.
GFX_RAW="https://github.com/renesas-rcar/rcar-gfx/raw/X5Hx/v1.12.1"
CMEM_URL="${CMEM_URL:-https://github.com/renesas-rcar/cmem.git}"
CMEM_SRCREV="${CMEM_SRCREV:-cbff149453ab1bb3597560cbfa3cec005bae0735}"
CMEM_BSIZE="${CMEM_BSIZE:-0x18000000}"
GLES_URL="${GLES_URL:-${GFX_RAW}/gfxdrv/GSX_KM_X5H.tar.bz2}"
GLES_SHA256="${GLES_SHA256:-9c36c8127c3a6c3e6882059ee11b665c98ff35ed0a4a61e1c2b3696c5b6cdc17}"
GLES_USER_URL="${GLES_USER_URL:-${GFX_RAW}/opengl/r8a78000_linux_gsx_binaries_gles.tar.bz2}"
GLES_USER_SHA256="${GLES_USER_SHA256:-85ad8645b856bef8963d7459529a6e5ce51b847469790588e9732275e12b8b6e}"
GLES_KO="rogue_km/binary_r8a78000_linux_nullws_drm_release/target_aarch64/kbuild/pvrsrvkm.ko"

# "<name>|<git|tar>|<url>|<srcrev or sha256>|<build subdir>|<.ko glob>|<install subdir>"
EXT_MODULES=(
	"cmem|git|${CMEM_URL}|${CMEM_SRCREV}|.|*.ko|extra"
	"gles|tar|${GLES_URL}|${GLES_SHA256}|rogue_km/build/linux/r8a78000_linux|${GLES_KO}|extra"
)

# cmem's Makefile uses KERNEL_SRC, the GPU one KERNELDIR.
export KERNELDIR="${KERNEL_DIR}"
export KERNEL_SRC="${KERNEL_DIR}"
# Same as build_kernel.sh: no '+' suffix, so the modules land in the same
# /lib/modules/<release> as the in-tree ones.
export LOCALVERSION=""
# Same warnings Yocto relaxes for the GPU driver (kernel-module-gles.bb).
GLES_KCFLAGS="-Wno-error=type-limits -Wno-type-limits -Wno-error=missing-field-initializers -Wno-missing-field-initializers"

# Stop early when the kernel has not been built: modules link against it.
kernel_is_built() {
	if [ ! -f "${KERNEL_DIR}/Module.symvers" ]; then
		echo "Error: ${KERNEL_DIR}/Module.symvers not found."
		echo "       Build the kernel first: ./main_build.sh kernel modules-install"
		exit 1
	fi
}

# Print the release string the in-tree modules were installed under.
kernel_release() {
	make -s -C "${KERNEL_DIR}" LOCALVERSION= kernelrelease 2>/dev/null | tail -1
}

# Clone a git source and check out the pinned revision.
fetch_git() {
	local name="$1" url="$2" rev="$3"
	local dir="${EXT_MODULES_SRC_DIR}/${name}"

	if [ ! -d "${dir}/.git" ]; then
		echo "Cloning ${url} -> ${dir}"
		mkdir -p "${EXT_MODULES_SRC_DIR}"
		git clone -q "${url}" "${dir}" || exit 1
	fi
	if ! git -C "${dir}" cat-file -e "${rev}^{commit}" 2>/dev/null; then
		git -C "${dir}" fetch -q --all --tags || exit 1
	fi
	echo "Checking out ${name} at ${rev}"
	git -C "${dir}" checkout -q -f "${rev}" || exit 1
	git -C "${dir}" clean -qxfd || exit 1
}

# Download and verify a tarball into the downloads cache, echoing its path.
fetch_tarball() {
	local url="$1" sha="$2"
	local tarball="${DOWNLOAD_DIR}/$(basename "${url}")"
	local got

	mkdir -p "${DOWNLOAD_DIR}"
	if [ ! -f "${tarball}" ] || [ "$(sha256sum "${tarball}" | cut -d' ' -f1)" != "${sha}" ]; then
		echo "Downloading ${url}" >&2
		curl -fsSL -o "${tarball}" "${url}" || return 1
	fi
	got="$(sha256sum "${tarball}" | cut -d' ' -f1)"
	if [ "${got}" != "${sha}" ]; then
		echo "Error: checksum mismatch for ${tarball}" >&2
		echo "       expected ${sha}" >&2
		echo "       got      ${got}" >&2
		return 1
	fi
	echo "${tarball}"
}

# Extract a verified tarball into the module source directory.
fetch_tar() {
	local name="$1" url="$2" sha="$3"
	local dir="${EXT_MODULES_SRC_DIR}/${name}"
	local tarball

	tarball="$(fetch_tarball "${url}" "${sha}")" || exit 1
	echo "Extracting ${name}"
	rm -rf "${dir}"
	mkdir -p "${dir}"
	tar xf "${tarball}" -C "${dir}" || exit 1
	echo "${sha}" > "${dir}/.srcrev"
}

# Fetch one module source by its type.
fetch_one() {
	local name="$1" type="$2" url="$3" rev="$4"
	case "${type}" in
		git) fetch_git "${name}" "${url}" "${rev}" ;;
		tar) fetch_tar "${name}" "${url}" "${rev}" ;;
		*)   echo "Error: unknown source type '${type}' for ${name}"; exit 1 ;;
	esac
}

# Re-fetch only when the source is missing or on another revision.
ensure_src() {
	local name="$1" type="$2" url="$3" rev="$4"
	local dir="${EXT_MODULES_SRC_DIR}/${name}"
	local have=""

	case "${type}" in
		git) have="$(git -C "${dir}" rev-parse HEAD 2>/dev/null)" ;;
		tar) have="$(cat "${dir}/.srcrev" 2>/dev/null)" ;;
	esac
	if [ -n "${have}" ] && [ "${have}" = "${rev}" ]; then
		echo "${name}: already at ${rev}"
		return 0
	fi
	fetch_one "${name}" "${type}" "${url}" "${rev}"
}

# Fetch every module source at its pinned revision.
mk_fetch() {
	local entry name type url rev
	for entry in "${EXT_MODULES[@]}"; do
		IFS='|' read -r name type url rev _ _ _ <<<"${entry}"
		fetch_one "${name}" "${type}" "${url}" "${rev}"
	done
}

# Build every module against KERNEL_DIR.
mk_build() {
	kernel_is_built
	local entry name type url rev sub
	echo '|============================================|'
	echo '|        Build out-of-tree modules           |'
	echo '|============================================|'
	for entry in "${EXT_MODULES[@]}"; do
		IFS='|' read -r name type url rev sub _ _ <<<"${entry}"
		ensure_src "${name}" "${type}" "${url}" "${rev}"
		echo "--- building ${name}"
		# Both makefiles break on host compiler flags.
		( unset CFLAGS CPPFLAGS CXXFLAGS LDFLAGS CC
		  make -C "${EXT_MODULES_SRC_DIR}/${name}/${sub}" -j"${JOBS:-$(nproc)}" \
			KCFLAGS="${GLES_KCFLAGS}" ) || exit 1
	done
}

# Copy the built .ko files into the staged module tree.
install_kos() {
	local dest="$1" kver="$2"
	local entry name koglob instdir ko found
	for entry in "${EXT_MODULES[@]}"; do
		IFS='|' read -r name _ _ _ _ koglob instdir <<<"${entry}"
		found=0
		for ko in "${EXT_MODULES_SRC_DIR}/${name}/"${koglob}; do
			[ -e "${ko}" ] || continue
			install -Dm 644 "${ko}" "${dest}/usr/lib/modules/${kver}/${instdir}/$(basename "${ko}")"
			echo "  ${instdir}/$(basename "${ko}")"
			found=1
		done
		if [ "${found}" -eq 0 ]; then
			echo "Error: no module built for ${name} (${koglob})"
			exit 1
		fi
	done
}

# Module options and headers, as the Yocto recipes install them.
install_module_config() {
	local dest="$1"
	install -d "${dest}/usr/lib/modules-load.d" "${dest}/usr/lib/modprobe.d"
	echo "cmemdrv" > "${dest}/usr/lib/modules-load.d/cmemdrv.conf"
	echo "options cmemdrv bsize=${CMEM_BSIZE}" > "${dest}/usr/lib/modprobe.d/cmemdrv.conf"
	install -Dm 644 "${EXT_MODULES_SRC_DIR}/cmem/cmemdrv.h" "${dest}/usr/include/linux/cmemdrv.h"
	echo "  modules-load.d/cmemdrv.conf, modprobe.d/cmemdrv.conf, include/linux/cmemdrv.h"
	# pvrsrvkm is not auto-loaded, as in Yocto (blacklisted there, loaded by
	# its pvrinit service after the GPU power domains are switched on).
}

# Stage the GPU user-space binaries; the firmware goes with the module.
install_gles_user() {
	local dest="$1"
	local tarball tmp

	tarball="$(fetch_tarball "${GLES_USER_URL}" "${GLES_USER_SHA256}")" || exit 1
	tmp="$(mktemp -d)"
	tar xf "${tarball}" -C "${tmp}" || { rm -rf "${tmp}"; exit 1; }

	# pvrsrvkm refuses firmware from another DDK release ("KM and FW version mismatch").
	install -d "${dest}/usr/lib/firmware"
	install -m 644 "${tmp}"/rogue/lib/firmware/* "${dest}/usr/lib/firmware/" || exit 1
	echo "  usr/lib/firmware/$(ls "${tmp}/rogue/lib/firmware" | tr '\n' ' ')"

	rm -rf "${GLES_USER_OUTPUT_DIR}"
	install -d "${GLES_USER_OUTPUT_DIR}"
	cp -a "${tmp}/rogue/etc" "${tmp}/rogue/usr" "${GLES_USER_OUTPUT_DIR}/" || exit 1
	# Same SONAME links as gles-user-module.bb.
	ln -sf libEGL.so "${GLES_USER_OUTPUT_DIR}/usr/lib/libEGL.so.1"
	ln -sf libGLESv2.so "${GLES_USER_OUTPUT_DIR}/usr/lib/libGLESv2.so.2"
	ln -sf libPVROCL.so "${GLES_USER_OUTPUT_DIR}/usr/lib/libPVROCL.so.1"
	rm -rf "${tmp}"
	echo "  GPU user space -> ${GLES_USER_OUTPUT_DIR}"
}

# Refresh modules.dep: modules_install ran depmod before these modules existed.
run_depmod() {
	local dest="$1" kver="$2"
	local depmod_bin
	depmod_bin="$(command -v depmod 2>/dev/null || echo /usr/sbin/depmod)"
	if [ ! -x "${depmod_bin}" ]; then
		echo "Error: depmod not found; install kmod."
		exit 1
	fi
	"${depmod_bin}" -b "${dest}/usr" "${kver}" || exit 1
	echo "  refreshed usr/lib/modules/${kver}/modules.dep"
}

# Build, then stage modules, config, firmware and user space.
mk_install() {
	local dest="${KERNEL_MODULES_OUTPUT_DIR}" kver

	mk_build
	kver="$(kernel_release)"
	if [ -z "${kver}" ] || [ ! -d "${dest}/usr/lib/modules/${kver}" ]; then
		echo "Error: no in-tree module tree for '${kver}' in ${dest}."
		echo "       Run first: ./main_build.sh kernel modules-install"
		exit 1
	fi

	echo '|============================================|'
	echo '|       Install out-of-tree modules          |'
	echo '|============================================|'
	install_kos "${dest}" "${kver}"
	install_module_config "${dest}"
	install_gles_user "${dest}"
	run_depmod "${dest}" "${kver}"
	pack_modules_tgz || exit 1
	echo "Installed out-of-tree modules to ${dest}"
}

# Run each module's own clean.
mk_clean() {
	local entry name sub
	for entry in "${EXT_MODULES[@]}"; do
		IFS='|' read -r name _ _ _ sub _ _ <<<"${entry}"
		if [ -d "${EXT_MODULES_SRC_DIR}/${name}/${sub}" ]; then
			echo "Cleaning ${name}"
			( unset CFLAGS CPPFLAGS CXXFLAGS LDFLAGS CC
			  make -C "${EXT_MODULES_SRC_DIR}/${name}/${sub}" clean ) || true
		fi
	done
}

# ---- Main ----
cmd="${1:-all}"
echo "Starting the out-of-tree module build '${cmd}' (PLATFORM=${PLATFORM})"
echo "Source directory: ${EXT_MODULES_SRC_DIR}"

case "${cmd}" in
	'fetch')   mk_fetch   ;;
	'all')     mk_build   ;;
	'install') mk_install ;;
	'clean')   mk_clean   ;;
	*)         show_help  ;;
esac

exit 0
