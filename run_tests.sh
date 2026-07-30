#!/bin/bash
# Run all gengo-mbus tests

set -e

cd "$(dirname "$0")"

GENGO_BIN="${GENGO_BIN:-gengo}"
if [ -x "../gengo/zig-out/bin/gengo" ]; then
    GENGO_BIN="../gengo/zig-out/bin/gengo"
fi

echo "=== test_decode.gengo ==="
"$GENGO_BIN" test/test_decode.gengo 2>&1

echo ""
echo "=== test_all.gengo ==="
"$GENGO_BIN" test/test_all.gengo 2>&1

echo ""
echo "=== test_fixed_data.gengo ==="
"$GENGO_BIN" test/test_fixed_data.gengo 2>&1

echo ""
echo "=== test_crc16.gengo ==="
"$GENGO_BIN" test/test_crc16.gengo 2>&1

echo ""
echo "=== test_edge_cases.gengo ==="
"$GENGO_BIN" test/test_edge_cases.gengo 2>&1

echo ""
echo "=== test_export.gengo ==="
"$GENGO_BIN" test/test_export.gengo 2>&1

echo ""
echo "=== test_corpus2.gengo ==="
"$GENGO_BIN" test/test_corpus2.gengo 2>&1

echo ""
echo "All test suites completed."
