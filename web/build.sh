#!/bin/sh
set -e
cd "$(dirname "$0")"
mkdir -p gengo
cp ../mbus.gengo gengo/mbus.gengo
echo "copied mbus.gengo → gengo/mbus.gengo"

cd gengo
rm -f mbus.zip
python3 -c "
import zipfile
with zipfile.ZipFile('mbus.zip', 'w', zipfile.ZIP_DEFLATED) as z:
    z.write('mbus.gengo', 'mbus.gengo')
"
echo "created gengo/mbus.zip (entry: mbus.gengo)"
cd ..
