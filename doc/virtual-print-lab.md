# CPCL virtual printer scope

The virtual job is an immutable snapshot. It interprets the actual single-label
byte stream using published Portakal Core 1.4.0's binary framing. Its CPCL scanner
consumes declared CG/EG bytes before returning text lines. That version does
not yet reconstruct inline TEXT, BARCODE or QR, so the adapter narrowly handles
the package-emitted text forms and feeds the existing CPCL preview encoder.
There is no second binary interpreter.

## Supported subset

- One explicit `! offset hDPI vDPI height copies` header, one immediate
  `PAGE-WIDTH`, optional FORM, final PRINT.
- Standard horizontal CG/EG (including long forms); binary CR/LF and spaces
  within graphics are data, not commands.
- Inline ASCII resident text with TEXT90/180/270 and SETMAG; its font/anchor
  remains approximate. Use rendered text encoded as CG for Khmer and other
  scripts. Native character encoding and firmware fonts are not emulated.
- LEFT/CENTER/RIGHT, LINE, BOX, horizontal INVERSE-LINE rectangle.
- BARCODE/VBARCODE and automatic-mask Model 2 B QR + payload + ENDQR as
  emitted by the current package. QR mask and firmware optimizations may
  differ. Optical decodability in software is not proof of printer quality.
- SPEED/TONE/CONTRAST and physical feed settings are validated but not
  simulated mechanically.

Unknown commands, storage, unsupported device modes, unknown encodings,
multiple sessions, missing print boundaries, malformed graphics and invalid
symbols fail closed. Inputs are bounded to 2 MiB and preview surfaces to 16 Mi
pixels; the Portakal scanner additionally caps raster payloads. The result
reports unsupported commands explicitly rather than drawing guessed content.
Clipping and quiet-zone warnings do not prevent viewing the label for diagnosis.
The profile mismatch rejects an inaccurate simulated result instead of
silently overriding the declared job.

Clipping uses software bounds. For QR, reserve four modules; for linear
barcodes the diagnostic conservatively reserves ten narrow modules at both
ends. Actual symbol specifications vary; quiet-zone overlap warnings use field
bounds (including graphics) rather than a physical optical inspection.
Transfer duration is calculated from byte count / supplied throughput and
does not include connection, spooler, buffering, feed or print-head delays.
PDFs use the selected calibrated dots/mm when a profile matches the job.

## Device profile and calibration

Nominal 203 DPI uses 8 dots/mm, nominal 300 DPI uses 12 dots/mm by default;
calibrated values are independently configurable. A known printer's density
can be measured by printing the 20 mm square and counting actual dimensions.
CPCL standard CG/EG means a set bit is black. There is no TSPL-style inversion
setting in this protocol; don't invert payloads based on another protocol.

Gap, black mark and continuous media are stored independently of print
geometry. For Link-OS-compatible devices, the opt-in setup payload uses
`media.type` and `media.sense_mode` as documented by Zebra
[mobile printer calibration](https://cpws.zebra.com/cpws/docs/comtec/mobile_printer_calibration.htm)
and the [CPCL Link-OS guide](https://www.zebra.com/content/dam/support-dam/en/documentation/unrestricted/guide/software/cpcl-link-os-pg-en.pdf).
It is never sent implicitly or embedded in a job. Verify sensor support and
physical media before sending any setup. Continuous media does not append FORM
by default. No configuration is persisted automatically.

## Physical acceptance

Before upgrading Thnam's existing CPCL dependency, use controlled synthetic
fixtures on each supported device: compare actual physical registration to
the calibration square; scan QR and barcode on real media; compare raster
orientation/bit polarity; test gap, mark and continuous stock; time measured
transport and output separately; verify no duplicate jobs on acknowledgements
or interrupted connections. The lab never opens hardware or submits jobs.

## Reproducible software validation

Run `flutter test` in the package and in `example/`. The example test
matrix covers five sample labels at both nominal resolutions and checks raw
reconstruction, clipping, quiet zones, PNG and PDF signatures. To generate an
independent decoder fixture:

```sh
CPCL_QA_OUTPUT=/tmp/cpcl-qa flutter test test/cpcl_virtual_printer_test.dart
zbarimg /tmp/cpcl-qa/native-symbols.png
```

Expected decoded data: QR `ORDER-2026-0001`, Code 128 `SKU12345`.
These payloads were independently decoded using system libzbar from the actual
byte-derived PNG (not by checking that a QR-shaped rectangle was drawn).
