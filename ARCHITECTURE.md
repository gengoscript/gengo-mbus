# gengo-mbus: Architecture & Design

## Overview

A Gengoscript decoder for M-Bus (Meter-Bus / EN 13757) frames, ported from
[pyMeterBus](https://github.com/ganehag/pyMeterBus). Transport-agnostic:
the caller provides hex string, gengo-mbus returns structured decode results.

## Project Structure

```
gengo-mbus/
  mbus.gengo          # Monolithic decoder (~1800 lines)
  cli.gengo           # CLI entry point (reads hex from stdin)
  test_all.gengo      # 8 unit tests (frame + telegram)
  test_decode.gengo   # 6 frame decode tests
  test_fixed_data.gengo  # 5 fixed data telegram tests
  test_crc16.gengo       # 4 CRC-16 frame tests
  test_edge_cases.gengo  # 16 edge case / error path tests
  test_export.gengo      # 8 serialization tests
  test_corpus2.gengo     # 39 real-world frame integration tests
  run_tests.sh        # Run all test suites
  ARCHITECTURE.md     # This file
```

## Monolithic Design

All types, parsers, and decoders live in `mbus.gengo`. Gengo's module system
supports splitting but the monolithic approach was chosen for v1 to avoid
cross-module type dependency issues and simplify compilation. The file is
organized top-to-bottom:

### 1. Constants & Imports (lines 1–230)

Imports `std` for println, byte operations, hex, etc. All named constants:
- Frame markers (`START_ACK = 0xE5`, `START_SHORT = 0x10`, `START_LONG = 0x68`)
- CI values (`CI_VARIABLE_DATA_LSB = 0x72`, `CI_FIXED_DATA_LSB = 0x73`, etc.)
- Header lengths, VIF special codes, filler/manufacturer bytes

### 2. Type Definitions (lines 81–256)

Enums: `FrameKind`, `ApplicationKind`, `ValueType`, `DataEncoding`,
`FunctionType`, `ControlFunction`, `Direction`, `Severity`.

Structs: `Frame`, `AckFrame`, `ShortFrame`, `ControlFrame`, `LongFrame`,
`ControlField`, `DataInformation`, `ValueInformation`, `Unit`,
`DecodedValue`, `DataRecord`, `VariableDataHeader`, `FixedDataHeader`,
`FixedDataUnit`, `FixedDataMediumUnit`,
`VariableDataTelegram`, `FixedDataTelegram`, `CompactDataTelegram`,
`FormatDataTelegram`, `Telegram`, `DecodeResult`, `Diagnostic`,
`DifEncodingEntry`, `VifRangeEntry`, `VifExtensionEntry`.

Variant types: `FrameBody`, `TelegramBody` (tagged unions).

### 3. Helper Functions (lines 257–370)

- `strip_hex()` / `hex_to_binary()` — input normalization
- `byte_at()` / `bytes_len()` / `bytes_slice()` / `bytes_to_ints()` — byte ops
- `int_to_hex()` / `nibble_to_int()` — conversion
- `power10()` — 10^exp for VIF multiplier
- `time_multiplier_value()` / `long_duration_multiplier_value()` — time unit helpers
- `checksum()` / `crc16_en13757()` — CRC-16/M-Bus (poly 0x3D65)

### 4. Frame Decoder (lines 373–530)

`decode_frame(hex_str)`:
1. Strip spaces, hex-decode to binary
2. First byte determines kind:
   - `0xE5` → ACK
   - `0x10` → Short (control + address + checksum)
   - `0x68` → Long or Control (check L-field)
3. Validate length
4. Detect checksum vs CRC-16 based on frame length:
   - `n == L + 6` → 1-byte checksum
   - `n >= L + 7` → 2-byte CRC-16
5. Validate integrity and stop byte
6. Return `Frame` with `kind`, `body` (variant), `checksum_valid`, `diagnostics`

### 5. DIF/DIFE Parser (lines 530–620)

`parse_dif(data, offset)`:
- Low nibble → `DifEncodingEntry` (encoding + length, see table below)
- Bit 6 → storage bit 0; DIFE bytes extend storage, tariff, subunit
- Bit 7 → extension follows

| Nibble | Encoding | Length |
|--------|----------|--------|
| 0x00   | no_data  | 0      |
| 0x01–04 | integer | 1–4    |
| 0x05   | real32   | 4      |
| 0x06   | integer  | 6      |
| 0x07   | integer  | 8      |
| 0x08   | no_data  | 0      |
| 0x09–0C | bcd     | 1–4    |
| 0x0D   | variable_length | — |
| 0x0E   | bcd      | 6      |
| 0x0F   | special_function | 0 |

### 6. VIF/VIFE Parser (lines 626–1030)

`parse_vif(data, offset)`:
- Mask off bit 7 (extension flag)
- `get_vif_range(bv)` — 35-entry if/else chain mapping byte ranges to VIF info
- `decode_base_vif(base)` — dispatches on 14 VIF ranges + special codes
- `decode_main_extension_vif(ext_bytes)` — handles `0xFD` chain (>70 entries)
- `decode_alternate_extension_vif(ext_bytes)` — handles `0xFB` chain
- `decode_record_error_vife(code)` — error enhancement codes
- Special VIFs: `0x7C` (custom VIF with inline text), `0x7E` (any VIF),
  `0x7F` (manufacturer-specific), `0x6F` (reserved)

VIF multiplier: stored as integer string, applied via `apply_decimal_shift()`
which either appends zeros (positive shift) or inserts a decimal point
(negative shift). Shift value 99 means "duration" (time-based unit) and is
applied as hours/minutes/seconds formatting.

### 7. Value Decoders (lines 1030–1240)

- `decode_bcd(data, lsb_order, strip_zeros)` — nibble-at-a-time BCD
- `decode_int(data, lsb_order)` — multi-byte integer with sign extension
- `decode_real(data)` — 4-byte IEEE 754 via `b.f32le_at()`
- `apply_decimal_shift(val_str, shift)` — power-of-10 scaling
- `decode_variable_length(data, lsb_order)` — LVAR marker dispatch:
  `0x00–0xBF` = N-byte string, `0xC0–0xCF` = N-byte BCD,
  `0xD0–0xDF` = N-byte integer, `0xE0–0xEF` = N-byte binary,
  `0xF0–0xF4` = 4(N-236)-byte binary, `0xF5`=48-byte, `0xF6`=64-byte
- `decode_date(data)` — 2-byte packed: year(7b) + month(4b) + day(5b)
- `decode_datetime(data)` — 4-byte packed: date + hour(5b) + minute(6b) + sec(5b)

### 8. Record Assembly (lines 1240–1370)

`decode_record(data, offset, lsb_order)`:
1. Parse DIF/DIFE → `DataInformation`
2. Parse VIF/VIFE → `ValueInformation`
3. Extract `data_length` bytes from DIF
4. Decode value bytes per encoding
5. Apply VIF multiplier for standard VIFs (not date/datetime/identification)
6. Return `DataRecord` or `UnknownRecord`

`decode_records(data, start_offset, mode)`:
- Loop: parse record, advance offset by consumed bytes
- `0x2F` = filler byte → stop
- `0xFD`/`0xFC` = manufacturer-specific → stop
- Errors in lenient mode: skip 1 byte and continue

### 9. Fixed Data Helpers (lines 1386–1530)

`fixed_data_medium_name(code)` — maps 4-bit medium code to string (water, gas, heat, etc.)

`fixed_data_unit_spec(code)` — maps 6-bit unit code to `FixedDataUnit` with label,
symbol, and power-of-10 shift. Handles all 64 unit codes grouped into ranges:
energy (Wh/kWh/MWh, kJ/MJ/GJ), power (W/kW/MW), flow rate (ml/l/m³), temperature
(degC_0_001), HCA, and special codes (same_but_historic, without_units).

`decode_fixed_header(data, lsb_order)`:
- Parses 8-byte header: identification (4 BCD), access_num, status, medium_unit (2 bytes)
- Extracts medium code from high bits of both medium/unit bytes
- Extracts counter_1_unit and counter_2_unit from low 6 bits of each byte
- Returns `FixedDataHeader` with fully parsed `FixedDataMediumUnit`

### 10. Telegram Decoder (lines 1530–1800)

`decode_telegram(frame)`:
- CI dispatch:
  - `0x72`/`0x76` → variable_data: parse 12-byte header, decode records
  - `0x73`/`0x77` → fixed_data: parse 8-byte header, 2×4-byte BCD counters with
    unit lookup, scaling, and undecoded_data capture
  - `0x80`/`0x81`/`0x82` → compact_data: stub (needs format template)
  - `0x83`/`0x84`/`0x85` → format_data: stub
  - `0x79`/`0x7B` → wireless encrypted: stub

Fixed data counter decoding:
- Decodes 4-byte BCD for each counter
- Resolves units from `FixedDataMediumUnit` in header
- "same_but_historic" counter inherits unit from counter_1
- Applies decimal scaling via `apply_decimal_shift()`
- Captures any trailing bytes as `undecoded_data`

Header decoders:
- `decode_variable_header()`: identification (4 BCD) + manufacturer (2-char) +
  version + medium + access_num + status + signature
- `decode_fixed_header()`: identification (4 BCD) + access_num + status +
  medium_unit (parsed into `FixedDataMediumUnit` with medium name and unit specs)

## Public API

```gengo
pub func decode(hex_str string) DecodeResult
    // Full pipeline: frame → telegram → result with diagnostics

pub func decode_one(hex_str string) ?Telegram
    // Convenience: decode, return telegram or null

pub func decode_frame(hex_str string) Frame
    // Frame-level only (no telegram parsing)

pub func decode_telegram(frame Frame) Telegram
    // Telegram-level from a decoded frame
```

## CLI

```bash
echo "<hex with optional spaces>" | gengo cli.gengo
```

Reads hex from stdin, calls `mbus.decode()`, prints structured output:
- Frame details (kind, checksum/CRC-16 value, validation status)
- Telegram kind
- For variable_data: header fields + records with values, units, and VIF names
- For fixed_data: header fields + counters with scaled values and units
- Diagnostics (if any)

## Export / Serialization

### JSON output

```gengo
pub func telegram_to_json(t Telegram) string
pub func frame_to_json(f Frame) string
pub func decode_result_to_json(r DecodeResult) string
```

Manually-built JSON strings (no `std.json` dependency due to Gengo's
static typing). Handles all nested structures:
- Variable data: header + records array with VIFs, units, values
- Fixed data: header with medium_unit + counters with scaling info
- Diagnostics array with severity, code, message, offset
- Frame: kind, checksum/CRC-16 value, validation status

### Flat map export

```gengo
pub func telegram_to_map(t Telegram) map[string]string
```

Returns dot-separated flat keys:
- `kind` → `"variable_data"`
- `header.identification` → `"00000021"`
- `records.0.vif_kind` → `"fabrication_number"`
- `records.0.value` → `"64000449"`
- `counters.0.unit_symbol` → `"l"`

Useful for quick inspection or filtering without parsing JSON.

## Key Gengoscript Patterns

- **Strings for binary**: `std.bytes.at(s, i)` returns `int` 0–255
- **No ternary**: use `if/else` blocks
- **No `while`**: use `for condition {}`
- **Empty struct literals fail**: write `var v T` instead of `T{}`
- **Hex literals with `E`**: before Gengo v0.5.0-preview, hex literals whose
  hexadecimal representation contains `E` (e.g. `0x6E`, `0xE5`) were parsed as
  `float`. After the fix, all hex literals correctly produce `int`.
- **No static maps by int key**: use if/else chains for lookup tables
- **No `[]T{}`**: write `x := []` for empty arrays
- **Variants over optional fields**: `FrameBody variant { ack AckFrame, ... }`
  enables pattern matching with `switch`
