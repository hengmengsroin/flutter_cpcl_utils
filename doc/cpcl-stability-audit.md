# CPCL stability audit

The fluent command API and encodings for valid ordinary CPCL jobs remain
unchanged. Declarative builds now roll back the byte buffer after a failed
command and coalesce concurrent asynchronous builds; callers receive separate
byte snapshots. Do not mutate a generator's fluent command stream while an
async build is running. Reset and synchronous builds explicitly reject a
pending async build.

## Command coverage and compatibility

Reviewed label initialization, DPI/offset/page width, alignment, speed,
density/contrast, country code, feed, resident text rotation/magnification,
SETLP, lines, boxes, inverse lines, horizontal/vertical barcodes, QR, EG/CG,
rendered text, FORM/PRINT and raw byte/command escape hatches. Raw commands
remain caller-controlled. Invalid empty linear barcode data is rejected before
writing a command: the Zebra manual warns that an empty payload can consume the
next command.

The Zebra [CPCL programming manual](https://www.zebra.com/content/dam/support-dam/en/documentation/unrestricted/guide/software/cpcl-pm-en.pdf#page=59)
defines barcode syntax and ratio codes (0–4 and 20–30, not literal widths).
Fixed-ratio barcode previews ignore the ratio; variable-ratio previews use
the specified wide/narrow ratio. QR payloads retain existing automatic mask
syntax. Native-font preview is an approximation, not a device emulator;
font coverage, exact positioning, firmware-specific barcode rendering,
persistent raw SETMAG/SETLP state and printer density are not certified.

The [Link-OS CPCL programming guide](https://www.zebra.com/content/dam/support-dam/en/documentation/unrestricted/guide/software/cpcl-link-os-pg-en.pdf#page=94)
specifies CG as binary bytes, with byte width up to 999 and height up to 65535.
EG uses ASCII hexadecimal. The raster path rejects oversized rasters rather
than truncating content, normalizes higher-depth source pixels, composites
straight alpha onto white and preserves MSB-first order and white padding.
Rendered text preview and wire bytes use the same one-bit raster conversion,
including threshold, background and padding.

The inspected Thnam DEV snapshot pins flutter_cpcl_utils 0.2.4 and uses the
fluent generator for native delivery labels and raster printing. This package
change does not change Thnam's dependency or deployment. Physical CPCL printer
acceptance is still required for supported printers and actual print quality.
