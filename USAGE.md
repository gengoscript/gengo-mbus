# gengo-mbus Usage Guide

This guide walks you through the M-Bus decoder step by step, from raw hex strings to structured data.

---

## Stage 0: What is M-Bus?

M-Bus (Meter-Bus, EN 13757) is a European standard for remote reading of utility meters (water, gas, electricity, heat). Meters send data as **frames** — structured binary messages. The gengo-mbus decoder takes these binary frames (provided as hex strings) and turns them into structured Gengo objects.

### The Frame

A typical M-Bus **long frame** looks like this in hex:

```
68 3D 3D 68 08 0B 72 21 00 00 00 B0 5C ... DD 16
n  L  L  n  C  A CI  <--------- payload ---------> CS
```

| Byte(s) | Meaning |
|---------|---------|
| `68`    | Start byte (marks frame beginning) |
| `3D 3D` | Length field (duplicated; must match) |
| `08`    | Control field (direction + function) |
| `0B`    | Address (0x0B = 11) |
| `72`    | CI field (0x72 = variable data, LSB order) |
| `...`   | Payload (data telegram content) |
| `DD`    | Checksum (sum of C+A+CI+payload, low byte) |
| `16`    | Stop byte |

The **payload** contains a **telegram** which in turn contains:
- A **header** (meter identification, manufacturer, medium type, status)
- **Data records** (DIF + VIF + value pairs, e.g. "volume = 123.45 m³")

---

## Stage 1: Decode Just the Frame

Before touching telegrams, let's understand the lowest layer: the **frame decoder**.

```gengo
mbus := import("./mbus")
std := import("std")

// A valid M-Bus long frame (from pyMeterBus fixtures)
hex_str := "683D3D68080B7221000000B05C021B120000000C784904006402750A0001FD711E2F2F0A6620020AFB1A310502FD971D00002F2F2F2F2F2F2F2F2F2F2F2F2F2F2FDD16"

// Decode only the frame envelope (does NOT parse payload as telegram)
f := mbus.decode_frame(hex_str)

// The frame tells us what kind of message arrived
std.io.println("Frame kind:", f.kind)           // FrameKind.long
std.io.println("Checksum:", f.checksum)          // 221 (= 0xDD)
std.io.println("Checksum valid?", f.checksum_valid) // true

// Frame has a 'body' field that is a variant (tagged union)
// For long frames, the body contains control, address, CI, and raw payload
if f.body != null {
    switch f.body {
        case .long as lf {
            std.io.println("  Length field:", lf.length)
            std.io.println("  Control byte:", lf.control.raw)
            std.io.println("  Direction:", lf.control.direction)   // slave_to_master
            std.io.println("  Function:", lf.control.function)     // rsp_ud
            std.io.println("  Address:", lf.address)
            std.io.println("  CI:", lf.ci)                        // 0x72
            std.io.println("  Payload (hex):", lf.payload)        // raw hex of payload
        }
        default { }
    }
}
```

### What just happened?

1. `decode_frame()` reads the hex string, converts it to binary
2. It checks the first byte (`0x68` = long frame start)
3. Validates the duplicated length fields match (`0x3D = 0x3D`)
4. Computes the checksum over C + A + CI + payload
5. Compares against the checksum byte at the end (`0xDD`)
6. Verifies the stop byte is `0x16`
7. Returns a `Frame` with all the parsed fields

If any validation fails, the frame still parses but `checksum_valid` is `false` and the `diagnostics` array contains error details.

---

## Stage 2: Full Decode — Variable Data Telegram

Most real M-Bus responses are **variable data telegrams** (CI = 0x72 or 0x76). These have a 12-byte header followed by a variable number of data records.

```gengo
// Same hex string as before
result := mbus.decode(hex_str)

// result is a DecodeResult with ok, frame, telegram, diagnostics
std.io.println("Decode OK?", result.ok)  // true

if result.telegram != null {
    t := result.telegram
    std.io.println("Telegram kind:", t.kind)  // ApplicationKind.variable_data

    // Access the body via variant switch
    if t.body != null {
        switch t.body {
            case .variable_data as vd {

                // ── Header ─────────────────────────────────────────────
                h := vd.header
                std.io.println("Identification:", h.identification)  // "00000021"
                std.io.println("Manufacturer:", h.manufacturer)      // "WEP"
                std.io.println("Version:", h.version)                // 2
                std.io.println("Medium:", h.medium)                  // 27
                std.io.println("Access #:", h.access_number)       // 18
                std.io.println("Status:", h.status)                // 0
                std.io.println("Signature:", h.signature)           // "0"

                // Status is a raw byte. Decode it into flags:
                flags := mbus.decode_status_flags(h.status)
                std.io.println("Power outage?", flags.power_outage)      // false
                std.io.println("Permanent error?", flags.permanent_error)  // false

                // ── Records ────────────────────────────────────────────
                std.io.println("Number of records:", std.core.len(vd.records))

                for i := 0; i < std.core.len(vd.records); i++ {
                    rec := vd.records[i]
                    std.io.println("")
                    std.io.println("Record", i + 1, ":")

                    // DIF = Data Information Field
                    std.io.println("  DIF encoding:", rec.dif.data_encoding)     // integer, bcd, real, etc.
                    std.io.println("  DIF length:", rec.dif.data_length)         // how many bytes the value uses
                    std.io.println("  Function:", rec.function)               // instantaneous, maximum, etc.
                    std.io.println("  Storage #:", rec.storage_number)         // which tariff/storage this is

                    // VIF = Value Information Field
                    std.io.println("  VIF kind:", rec.vif.vif_kind)             // e.g. "volume", "energy", "date"
                    std.io.println("  Unit name:", rec.vif.unit.name)           // e.g. "volume"
                    std.io.println("  Unit symbol:", rec.vif.unit.symbol)      // e.g. "m^3"
                    std.io.println("  Multiplier:", rec.vif.multiplier)        // power-of-10 shift

                    // Decoded value
                    std.io.println("  Value:", rec.value.value)                // the string representation
                    std.io.println("  Value type:", rec.value.val_type)      // integer, decimal, date, etc.
                    std.io.println("  Scaled?", rec.value.scaled)             // true if multiplier applied
                }
            }
            default { std.io.println("(not a variable data telegram)") }
        }
    }
}
```

### Understanding DIF + VIF + Value

Each record is a **DIF + VIF + value** triple:

**DIF** (Data Information Field) tells you:
- How the value is encoded (`integer`, `bcd`, `real`, `date`, etc.)
- How many bytes the value occupies (1, 2, 4, 6, 8)
- The function type (`instantaneous`, `maximum`, `minimum`)
- Storage number and tariff

**VIF** (Value Information Field) tells you:
- What the value *means* (`volume`, `energy`, `temperature`, `fabrication_number`)
- The physical unit (`m³`, `kWh`, `°C`)
- A multiplier (power-of-10 shift, e.g. ×0.001 for milliliters)

**Value** is the actual decoded number/date/text.

Example: A water meter might send:
- DIF: `0x0C` → BCD encoding, 4 bytes
- VIF: `0x13` → volume, unit = m³, multiplier = 0 (×1)
- Value bytes: `0x78 0x56 0x34 0x12` → BCD decode → "12345678"
- With multiplier 0: final value = "12345678" m³

---

## Stage 3: Fixed Data Telegrams

Some meters use **fixed data** format (CI = 0x73 or 0x77). These have a rigid structure:
- 8-byte header
- Exactly 2 counters (4 bytes each, BCD encoded)
- No DIF/VIF chains — the medium/unit byte tells you what the counters measure

```gengo
fixed_hex := "68131368080b73000000000100293e78563412000000000216"

result := mbus.decode(fixed_hex)
std.io.println("Kind:", result.telegram.kind)  // fixed_data

if result.telegram.body != null {
    switch result.telegram.body {
        case .fixed_data as fd {
            // Header
            h := fd.header
            std.io.println("ID:", h.identification)
            std.io.println("Access #:", h.access_number)
            std.io.println("Status:", h.status)

            // Medium/unit field is parsed into a structured object
            if h.medium_unit != null {
                mu := h.medium_unit
                std.io.println("Medium:", mu.medium)           // "other", "water", "gas", etc.
                std.io.println("Medium code:", mu.medium_code) // 0..15

                // Counter 1 unit
                std.io.println("Counter 1 unit:", mu.counter_1_unit.label)
                                                  // "l" = liters
                                                  // "m3" = cubic meters
                                                  // "kWh" = kilowatt-hours
                std.io.println("Counter 1 symbol:", mu.counter_1_unit.symbol)
                std.io.println("Counter 1 shift:", mu.counter_1_unit.shift)
                                                  // 0 = ×1, 1 = ×10, -3 = ×0.001

                // Counter 2 unit
                std.io.println("Counter 2 unit:", mu.counter_2_unit.label)
                // If label is "same_but_historic", counter 2 inherits counter 1's unit
            }

            // Counters are DecodedValue objects with scaling applied
            for i := 0; i < std.core.len(fd.counters); i++ {
                c := fd.counters[i]
                std.io.println("Counter", i + 1, ":", c.value, c.unit.symbol)
            }

            // Trailing bytes (if payload > 16 bytes)
            if fd.undecoded_data != "" {
                std.io.println("Extra bytes:", fd.undecoded_data)
            }
        }
        default { }
    }
}
```

### The Medium/Unit Byte

In fixed data, the last 2 bytes of the header (bytes 6-7) encode both the medium and the counter units:

```
Byte 6: [medium_lo:2][counter1_code:6]
Byte 7: [medium_hi:2][counter2_code:6]

medium = (medium_hi << 2) | medium_lo
```

The `medium` selects the meter type:
- 0x07 = water
- 0x03 = gas
- 0x04 = heat
- etc.

The `counter_code` selects the unit from a 64-entry table:
- 0x29 = liters (l), shift=0
- 0x2A = liters ×10 (l_10), shift=1
- 0x2C = cubic meters (m³), shift=0
- 0x3E = same as counter 1 (historic value)

---

## Stage 4: Working with Records

### Filtering by VIF kind

```gengo
result := mbus.decode(hex_str)

if result.telegram.body != null {
    switch result.telegram.body {
        case .variable_data as vd {
            // Find all volume records
            for rec in vd.records {
                if rec.vif.vif_kind == "volume" {
                    std.io.println("Volume:", rec.value.value, rec.vif.unit.symbol)
                }
            }

            // Find all date/datetime records
            for rec in vd.records {
                if rec.value.val_type == mbus.ValueType.date {
                    std.io.println("Date:", rec.value.value)
                }
                if rec.value.val_type == mbus.ValueType.datetime {
                    std.io.println("DateTime:", rec.value.value)
                }
            }

            // Find records with scaling applied
            for rec in vd.records {
                if rec.value.scaled {
                    std.io.println("Scaled value:", rec.value.value, rec.vif.unit.symbol)
                }
            }

            // Find maximum values
            for rec in vd.records {
                if rec.function == mbus.FunctionType.maximum {
                    std.io.println("Max:", rec.value.value, rec.vif.unit.symbol)
                }
            }
        }
        default { }
    }
}
```

### Accessing raw bytes

Every struct has a `raw` field with the original hex bytes:

```gengo
rec := vd.records[0]
std.io.println("Record raw hex:", rec.raw)
std.io.println("DIF raw hex:", rec.dif.raw)
std.io.println("VIF raw hex:", rec.vif.raw)
std.io.println("Value raw hex:", rec.value.raw)
```

---

## Stage 5: Export to JSON

The decoder provides JSON serialization without depending on `std.json` (which has typing constraints in Gengo).

### Telegram JSON

```gengo
result := mbus.decode(hex_str)
json_str := mbus.telegram_to_json(result.telegram)
std.io.println(json_str)
```

Output (pretty-printed for clarity):
```json
{
  "kind": "variable_data",
  "body": {
    "header": {
      "identification": "00000021",
      "manufacturer": "WEP",
      "version": 2,
      "medium": 27,
      "access_number": 18,
      "status": 0,
      "signature": "0"
    },
    "records": [
      {
        "vif_kind": "fabrication_number",
        "unit_name": "fabrication_number",
        "unit_symbol": "",
        "multiplier": 0,
        "value": {
          "value": "64000449",
          "type": "decimal",
          "unit_name": "fabrication_number",
          "unit_symbol": "",
          "scaled": false
        },
        "function": "instantaneous",
        "storage_number": 0
      }
    ],
    "more_records_follow": false
  },
  "diagnostics": []
}
```

### Frame JSON

```gengo
f := mbus.decode_frame(hex_str)
json_str := mbus.frame_to_json(f)
std.io.println(json_str)
```

### Complete decode result JSON

```gengo
result := mbus.decode(hex_str)
json_str := mbus.decode_result_to_json(result)
std.io.println(json_str)
```

This includes both the frame and telegram, plus any diagnostics.

---

## Stage 6: Export to Flat Map

For quick lookup without JSON parsing, use `telegram_to_map()`:

```gengo
result := mbus.decode(hex_str)
m := mbus.telegram_to_map(result.telegram)

// Keys are dot-separated
std.io.println("kind:", m["kind"])
std.io.println("header.identification:", m["header.identification"])
std.io.println("header.manufacturer:", m["header.manufacturer"])
std.io.println("records.0.vif_kind:", m["records.0.vif_kind"])
std.io.println("records.0.value:", m["records.0.value"])
std.io.println("records.0.unit_symbol:", m["records.0.unit_symbol"])
std.io.println("records.0.scaled:", m["records.0.scaled"])
```

This is useful when you want to:
- Extract a single field without traversing structs
- Build a CSV from a list of telegrams
- Filter records by pattern matching on keys

---

## Stage 7: Error Handling

### Invalid input

```gengo
// Empty string
result := mbus.decode("")
std.io.println("OK:", result.ok)  // false
for d in result.diagnostics {
    std.io.println("[", d.severity, "]", d.code, ":", d.msg)
    // [error] invalid_hex: invalid hex input
}
```

### Bad checksum

```gengo
// Corrupt the last byte before the stop byte
bad_hex := "683D3D68080B7221000000B05C021B120000000C784904006402750A0001FD711E2F2F0A6620020AFB1A310502FD971D00002F2F2F2F2F2F2F2F2F2F2F2F2F2F2FDE16"
//                                                          ^ changed DD to DE

result := mbus.decode(bad_hex)
std.io.println("OK:", result.ok)  // true (frame decodes, but checksum invalid)
std.io.println("Checksum valid:", result.frame.checksum_valid)  // false

// Frame diagnostics show the error
for d in result.frame.diagnostics {
    std.io.println("Frame diag:", d.code, ":", d.msg)
    // [error] checksum: checksum mismatch
}
```

Note: `result.ok` is `true` because the frame structure is valid and the telegram body is parseable. The checksum failure is reported as a frame-level diagnostic.

### Truncated payload

```gengo
// A frame that claims length=6 but only has 3 bytes of payload
trunc_hex := "68060668080B720102038B16"

result := mbus.decode(trunc_hex)
std.io.println("OK:", result.ok)  // false
if result.telegram != null {
    for d in result.telegram.diagnostics {
        std.io.println("Telegram diag:", d.code, ":", d.msg)
        // [error] truncated_variable_header: variable data telegram too short for header
    }
}
```

### Diagnostics structure

Every `Diagnostic` has:
- `severity`: info, warning, error, fatal
- `code`: short error code string
- `msg`: human-readable message
- `offset`: byte offset in the input (or null)

The `DecodeResult` merges frame-level and telegram-level diagnostics into one array.

---

## Stage 8: CLI Usage

The CLI reads hex from stdin and prints structured output.

```bash
# Basic usage
echo "683D3D68080B7221000000B05C021B12...DD16" | gengo cli.gengo

# With spaces (optional)
echo "68 3D 3D 68 08 0B 72 21 00 00 00 B0 5C ... DD 16" | gengo cli.gengo

# From a file
cat meter.hex | gengo cli.gengo
```

Output:
```
enter hex: Frame:
  kind:       long
  checksum:   221
  checksum_valid: true

Telegram:
  kind: variable_data
Header:
  identification: 00000021
  manufacturer:   WEP
  version:        2
  medium:         27
  access_number:  18
  status:         0
  signature:      0
Records: (3)
  1. fabrication_number
     unit:  fabrication_number ()
     value: 64000449
  2. manufacturer
     unit:  manufacturer ()
     value: 10
  3. dimensionless
     unit:  dimensionless ()
     value: 30
```

If decoding fails:
```
enter hex: Frame:
  kind:       unknown
  checksum:   null
  checksum_valid: null
  diagnostics:
    [error] invalid_hex: invalid hex input

No telegram decoded
```

---

## Stage 9: Advanced Patterns

### Decoding many frames

```gengo
frames := [
    "683D3D68080B72...DD16",
    "68131368080B73...0216",
    "68050568080B7201...XX16",
]

for frame_hex in frames {
    result := mbus.decode(frame_hex)
    if result.ok {
        m := mbus.telegram_to_map(result.telegram)
        std.io.println(m["kind"], ":", m["header.identification"])
    } else {
        std.io.println("FAILED:", frame_hex)
        for d in result.diagnostics {
            std.io.println("  ", d.code, ":", d.msg)
        }
    }
}
```

### Finding the decode_one shortcut

If you only need the telegram (not the frame):

```gengo
tel := mbus.decode_one(hex_str)
if tel != null {
    std.io.println("Kind:", tel.kind)
}
```

### Converting all records to a simple list

```gengo
result := mbus.decode(hex_str)
if result.telegram.body != null {
    switch result.telegram.body {
        case .variable_data as vd {
            for rec in vd.records {
                std.io.println(rec.vif.vif_kind, "=", rec.value.value, rec.vif.unit.symbol)
            }
        }
        case .fixed_data as fd {
            for c in fd.counters {
                std.io.println(c.value, c.unit.symbol)
            }
        }
        default { }
    }
}
```

---

## Complete Reference

### Public API Functions

```gengo
// Decode a hex string to a full result (frame + telegram)
pub func decode(hex_str string) DecodeResult

// Convenience: decode and return just the telegram
pub func decode_one(hex_str string) ?Telegram

// Decode only the frame layer (no telegram parsing)
pub func decode_frame(hex_str string) Frame

// Decode a telegram from an already-parsed frame
pub func decode_telegram(frame Frame) Telegram

// Export to JSON strings
pub func telegram_to_json(t Telegram) string
pub func frame_to_json(f Frame) string
pub func decode_result_to_json(r DecodeResult) string

// Export to flat map
pub func telegram_to_map(t Telegram) map[string]string

// Decode status byte into named flags
pub func decode_status_flags(status_byte int) StatusFlags
```

### Key Types

```gengo
// Frame kinds
FrameKind: ack, short, control, long, unknown

// Application kinds
ApplicationKind: variable_data, fixed_data, compact_data, format_data,
                 manufacturer_specific, encrypted, unknown

// Value types
ValueType: none, integer, decimal, string, binary, date, datetime, unknown

// Function types (in DIF)
FunctionType: instantaneous, maximum, minimum, error_state, special_function, unknown
```

### Struct Hierarchy

```
DecodeResult
├── ok: bool
├── frame: ?Frame
│   ├── kind: FrameKind
│   ├── body: ?FrameBody (variant)
│   │   ├── .long(LongFrame)
│   │   │   ├── control: ControlField
│   │   │   ├── address: int
│   │   │   ├── ci: int
│   │   │   └── payload: string (hex)
│   │   ├── .short(ShortFrame)
│   │   ├── .control(ControlFrame)
│   │   └── .ack(AckFrame)
│   ├── checksum: ?int
│   ├── checksum_valid: ?bool
│   └── diagnostics: []Diagnostic
├── telegram: ?Telegram
│   ├── kind: ApplicationKind
│   ├── body: ?TelegramBody (variant)
│   │   ├── .variable_data(VariableDataTelegram)
│   │   │   ├── header: VariableDataHeader
│   │   │   │   ├── identification, manufacturer, version, medium
│   │   │   │   ├── access_number, status, signature
│   │   │   ├── records: []DataRecord
│   │   │   │   ├── dif: DataInformation (encoding, length, function, storage, tariff)
│   │   │   │   ├── vif: ValueInformation (kind, unit, multiplier)
│   │   │   │   ├── value: DecodedValue (value string, type, unit, scaled)
│   │   │   │   └── function, storage_number, tariff, subunit
│   │   │   └── more_records_follow: bool
│   │   ├── .fixed_data(FixedDataTelegram)
│   │   │   ├── header: FixedDataHeader
│   │   │   │   ├── identification, access_number, status
│   │   │   │   └── medium_unit: ?FixedDataMediumUnit
│   │   │   │       ├── medium, medium_code
│   │   │   │       ├── counter_1_unit: FixedDataUnit
│   │   │   │       └── counter_2_unit: FixedDataUnit
│   │   │   ├── counters: []DecodedValue
│   │   │   └── undecoded_data: string
│   │   ├── .compact_data(CompactDataTelegram)
│   │   └── .format_data(FormatDataTelegram)
│   └── diagnostics: []Diagnostic
└── diagnostics: []Diagnostic
```

---

## Notes

- **Hex strings** can contain optional spaces — the decoder strips them automatically.
- **Invalid hex** (non-hex characters, odd length, empty string) returns `FrameKind.unknown` with diagnostics.
- **Checksum vs CRC-16**: The decoder auto-detects. Standard frames use 1-byte checksum; some meters use 2-byte CRC-16. Both are validated.
- **Lenient mode** (default): The record decoder skips malformed records instead of stopping. Use `DecodeMode.strict` to stop on first error.
- **Manufacturer-specific**: Bytes `0x0F` and `0x1F` in the DIF indicate manufacturer-specific data. The decoder stops record parsing at these bytes.
- **Date/DateTime**: VIF kinds `0x6C` (date) and `0x6D` (datetime) trigger automatic packed-date decoding.
