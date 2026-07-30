# gengo-mbus: Architecture & Design

## Overview

A Gengoscript decoder for M-Bus (Meter-Bus / EN 13757) frames, ported from
[pyMeterBus](https://github.com/ganehag/pyMeterBus). Transport-agnostic:
the caller provides hex string, gengo-mbus returns structured decode results.

## Project Structure

```
gengo-mbus/
  mbus.gengo          # Monolithic decoder (~2300 lines)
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

### 1. Imports & Core Types (top)

Imports `std` for println, byte operations, hex, etc.

All named constants for frame markers, CI values, VIF special codes, header
lengths, filler/manufacturer bytes.

Struct, enum, and variant type definitions: `FrameKind`, `ApplicationKind`,
`ValueType`, `DataEncoding`, `FunctionType`, `ControlFunction`, `Direction`,
`Severity`, `Frame`, `Telegram`, `DecodeResult`, `Diagnostic`,
`DataInformation`, `ValueInformation`, `DataRecord`, `VariableDataTelegram`,
`FixedDataTelegram`, `CompactDataTelegram`, `FormatDataTelegram`, and all
internal types. Variant types: `FrameBody`, `TelegramBody`.

### 2. Internal Helpers

- `strip_hex()` / `hex_to_binary()` — input normalization
- `bytes_slice()` — byte slice helper
- `time_multiplier_value()` / `long_duration_multiplier_value()` — time unit helpers
- `checksum()` / `crc16_en13757()` — 1-byte and 2-byte CRC/M-Bus (poly 0x3D65)

### 3. Frame Decoder

`decode_frame(hex_str)`:
1. Strip spaces, hex-decode to binary
2. First byte determines kind:
   - `0xE5` → ACK
   - `0x10` → Short (control + address + checksum)
   - `0x68` → Long or Control (check L-field)
3. Validate length, duplicated L-fields, stop byte
4. Auto-detect checksum vs CRC-16 from total length
5. Return `Frame` with `kind`, `body` (variant), `checksum_valid`, `diagnostics`

### 4. DIF/DIFE Parser

`parse_dif(data, offset)`:
- Low nibble → `DifEncodingEntry` (encoding + length)
- DIF bit 6 + DIFE bytes → storage number, tariff, subunit
- DIF bit 7 → extension chain follows

### 5. VIF/VIFE Parser

`parse_vif(data, offset)`:
- `get_vif_range(bv)` — byte range lookup for 35 VIF categories
- `decode_base_vif(base)` — standard VIF dispatch
- `decode_main_extension_vif(ext_bytes)` — handles `0xFD` chain (>70 entries)
- `decode_alternate_extension_vif(ext_bytes)` — handles `0xFB` chain
- Special VIFs: `0x7C` (custom VIF with inline text), `0x7E` (any VIF),
  `0x7F` (manufacturer-specific)

### 6. Value Decoders

- `decode_bcd()` — nibble-at-a-time BCD
- `decode_int()` — multi-byte integer with sign extension
- `decode_real()` — 4-byte IEEE 754 via `b.f32le_at()`
- `apply_decimal_shift()` — power-of-10 scaling
- `decode_variable_length()` — LVAR marker dispatch for strings, BCD, binary
- `decode_date()` — 2-byte packed date
- `decode_datetime()` — 4-byte packed datetime

### 7. Record Assembly

`decode_record(data, offset, lsb_order)`:
1. Parse DIF/DIFE → `DataInformation`
2. Parse VIF/VIFE → `ValueInformation`
3. Extract and decode value bytes per encoding
4. Apply VIF multiplier for measurable quantities

`decode_records(data, offset, mode)`:
- Loop: parse record, advance offset by consumed bytes
- `0x2F` = filler byte → stop
- `0xFD`/`0xFC` = manufacturer-specific → stop
- In lenient mode: skip 1 byte on error and continue

### 8. Fixed Data Decoder

- `fixed_data_medium_name(code)` — maps 4-bit medium code to string
- `fixed_data_unit_spec(code)` — maps 6-bit unit code to `FixedDataUnit`
- `decode_fixed_header()` — parses 8-byte fixed data header

Fixed data counter decoding:
- 2×4-byte BCD counters resolved via medium/unit byte
- "same_but_historic" inherits counter_1's unit
- Decimal scaling applied automatically

### 9. Telegram Decoder

`decode_telegram(frame)` — CI dispatch:
- `0x72`/`0x76` → variable_data
- `0x73`/`0x77` → fixed_data
- `0x79`/`0x7B` → compact_data (stub)
- `0x69`/`0x6A`/`0x6B` → format_data (stub)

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

pub func checksum(hex_str string) ?int
    // Compute 1-byte checksum of hex string data

pub func crc16_en13757(hex_str string) ?int
    // Compute M-Bus CRC-16 (poly 0x3D65)

pub func decode_status_flags(status_byte int) StatusFlags
    // Decode status byte into named bit flags

pub func telegram_to_json(t Telegram) string
pub func frame_to_json(f Frame) string
pub func decode_result_to_json(r DecodeResult) string
    // Export to JSON (manually built, no std.json dependency)

pub func telegram_to_map(t Telegram) map[string]string
    // Export to flat dot-separated key-value map
```

Internal-only functions (not part of public API) include the DIF/VIF parsers,
value decoders (`decode_bcd`, `decode_int`, `decode_real`, etc.), record
assembly, and header decoders. These may change without notice.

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
