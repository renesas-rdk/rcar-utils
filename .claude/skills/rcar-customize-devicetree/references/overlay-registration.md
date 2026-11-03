# Adding an overlay: worked example

Every command and output below was executed against this repo. The example
overlay was added, built, broken on purpose to prove the build-time check works,
then reverted.

## The four places, again

| # | File | Registers |
|---|---|---|
| 1 | `workspace/linux-sh/arch/arm64/boot/dts/renesas/r8a779g3-sparrow-hawk-<f>.dtso` | the source |
| 2 | `workspace/linux-sh/arch/arm64/boot/dts/renesas/Makefile` | how to compile it |
| 3 | `FIT_OVERLAY_IMAGES` in `local-build-scripts/build_fitimage.sh` | the FIT image node |
| 4 | `FIT_OVERLAY_CONFIGS` in `local-build-scripts/build_fitimage.sh` | the selectable config |

## 1. The source

`workspace/linux-sh/arch/arm64/boot/dts/renesas/r8a779g3-sparrow-hawk-smoketest.dtso`:

```dts
// SPDX-License-Identifier: (GPL-2.0-only OR BSD-2-Clause)
/dts-v1/;
/plugin/;

&{/} {
	rcar-utils-smoketest {
		compatible = "rcar-utils,smoketest";
		status = "okay";
	};
};
```

`&{/}` targets the root by path. Real overlays normally target a label the base
DTS exports (`&i2c0`, `&csi40`), or a full path when it does not.

Start from `r8a779g3-sparrow-hawk-fan-pwm.dtso`. It is the smallest real one, and
its header comment documents the sysfs interface, which is the convention here.

## 2. Kernel Makefile

Three lines, added beside the other Sparrow Hawk entries (~line 97+ of
`workspace/linux-sh/arch/arm64/boot/dts/renesas/Makefile`):

```make
dtb-$(CONFIG_ARCH_R8A779G0) += r8a779g3-sparrow-hawk-smoketest.dtbo
r8a779g3-sparrow-hawk-smoketest-dtbs := r8a779g3-sparrow-hawk.dtb r8a779g3-sparrow-hawk-smoketest.dtbo
dtb-$(CONFIG_ARCH_R8A779G0) += r8a779g3-sparrow-hawk-smoketest.dtb
```

- Line 1 compiles the overlay to a `.dtbo`, the blob the FIT embeds.
- Lines 2 and 3 build a **pre-merged** `.dtb` (base + overlay applied at build
  time). Nothing consumes this artifact. Keep the lines, because producing it
  **fails the build** when the overlay does not apply.

## 3 + 4. FIT registration

In `local-build-scripts/build_fitimage.sh`, add to `FIT_OVERLAY_IMAGES`:

```sh
"fdt-smoketest|${BOARD_DTB}-smoketest.dtbo"
```

and to `FIT_OVERLAY_CONFIGS`:

```sh
"smoketest|fdt-smoketest|"
```

Formats:

- `FIT_OVERLAY_IMAGES`: `"<fdt node label>|<dtbo file name>"`
- `FIT_OVERLAY_CONFIGS`: `"<config name>|<fdt node label>|<comment>"`

The config name is what `boot.cmd` appends as `#smoketest`. Two config entries
may point at one node, which is how the `rpi-display-2` and `waveshare-panel`
aliases are kept for backward compatibility:

```sh
"rpi-display-2|fdt-rpi-display-2-7in| // For backward compatibility"
"rpi-display-2-7in|fdt-rpi-display-2-7in|"
```

## 5. Build

```bash
./scripts/rcar-driver.sh build kernel dtbs
./scripts/rcar-driver.sh build fitimage image
```

The kernel build shows both steps:

```
  DTC     arch/arm64/boot/dts/renesas/r8a779g3-sparrow-hawk-smoketest.dtbo
  OVL     arch/arm64/boot/dts/renesas/r8a779g3-sparrow-hawk-smoketest.dtb
```

`DTC` compiled the overlay; `OVL` applied it to the base. Both must appear.

## 6. Confirm it landed in the FIT

```bash
mkimage -l workspace/fitimage/fitImage | grep -i smoketest
```

```
 Image 14 (fdt-smoketest)
 Configuration 11 (smoketest)
  FDT:          fdt-smoketest
```

An `Image` line **and** a `Configuration` line. One without the other means
place 3 or place 4 is missing.

## Proof the build-time check works

Point the overlay at a node that does not exist:

```dts
/dts-v1/;
/plugin/;
&{/nonexistent-node-xyz} {
	status = "okay";
};
```

```bash
./scripts/rcar-driver.sh build kernel dtbs
```

```
  DTC     arch/arm64/boot/dts/renesas/r8a779g3-sparrow-hawk-smoketest.dtbo
  OVL     arch/arm64/boot/dts/renesas/r8a779g3-sparrow-hawk-smoketest.dtb
Failed to apply '...-smoketest.dtbo': FDT_ERR_NOTFOUND
make[3]: *** [scripts/Makefile.dtbs:85: ...-smoketest.dtb] Error 1
```

The build exits **1**. `DTC` still succeeded, because `dtc` compiles a broken
overlay without error. Only the `OVL` step catches it, and only because lines 2
and 3 of the Makefile exist. Without them, this failure appears only on the board.

`rcar-driver.sh verify` is the second check. It tests every `.dtbo` against the
base with `fdtoverlay` after the build.

## Removing an overlay

Reverse order, all four places, then rebuild:

```bash
./scripts/rcar-driver.sh build kernel dtbs
./scripts/rcar-driver.sh build fitimage image
mkimage -l workspace/fitimage/fitImage | grep -c smoketest   # expect 0
```

The build does **not** clean stale `.dtbo`/`.dtb` files. Delete them from
`workspace/linux-sh/arch/arm64/boot/dts/renesas/`, or the fitimage target may still stage
a blob whose source is gone.

Also remove any `#<name>` reference from `boot.cmd`
(`rcar-customize-boot`); selecting a configuration that no longer exists
fails at boot.
