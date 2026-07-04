#!/bin/bash
# Run all gengo-mbus tests

set -e

cd "$(dirname "$0")"

echo "=== test_decode.gengo ==="
gengo test_decode.gengo 2>&1

echo ""
echo "=== test_all.gengo ==="
gengo test_all.gengo 2>&1

echo ""
echo "=== test_fixed_data.gengo ==="
gengo test_fixed_data.gengo 2>&1

echo ""
echo "=== test_crc16.gengo ==="
gengo test_crc16.gengo 2>&1

echo ""
echo "=== test_edge_cases.gengo ==="
gengo test_edge_cases.gengo 2>&1

echo ""
echo "=== test_export.gengo ==="
gengo test_export.gengo 2>&1

echo ""
echo "=== test_corpus2.gengo ==="
gengo test_corpus2.gengo 2>&1

echo ""
echo "All test suites completed."
