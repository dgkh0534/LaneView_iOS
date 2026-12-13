#!/usr/bin/env bash
set -euo pipefail
version=1.20.0
base="https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/$version/microsoft.ml.onnxruntime.$version.nupkg"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p Vendor
poddir="$PWD/Vendor/onnxruntime-c"
rm -rf "$poddir"
mkdir -p "$poddir/Headers"
curl --fail --show-error --silent --location --retry 3 "$base" -o "$work/ort.nupkg"
# Verify against the documented NuGet catalog digest (SHA-512).
python3 - "$work" "$version" <<'PYHASH'
import base64,hashlib,json,pathlib,sys,urllib.request,urllib.parse
p=pathlib.Path(sys.argv[1]); version=sys.argv[2]
def fetch(url):
 if urllib.parse.urlparse(url).scheme!='https': raise SystemExit('Insecure metadata URL')
 with urllib.request.urlopen(url,timeout=45) as f: return json.load(f)
idx=fetch('https://api.nuget.org/v3/index.json')
base=next(r['@id'] for r in idx['resources'] if r['@type']=='RegistrationsBaseUrl/3.6.0')
leaf=fetch(base.rstrip('/')+'/microsoft.ml.onnxruntime/'+version+'.json')
entry=leaf['catalogEntry']; entry=fetch(entry) if isinstance(entry,str) else entry
if entry['packageHashAlgorithm'].upper()!='SHA512': raise SystemExit('Unexpected NuGet hash algorithm')
actual=base64.b64encode(hashlib.sha512((p/'ort.nupkg').read_bytes()).digest()).decode()
if actual!=entry['packageHash']: raise SystemExit('NuGet SHA-512 mismatch')
print('NuGet SHA-512: verified against catalog')
PYHASH
unzip -q "$work/ort.nupkg" 'runtimes/ios/native/onnxruntime.xcframework.zip' -d "$work"
unzip -q "$work/runtimes/ios/native/onnxruntime.xcframework.zip" -d "$work/framework"
framework=$(find "$work/framework" -type d -name onnxruntime.xcframework -print -quit)
test -n "$framework"
cp -R "$framework" "$poddir/"
headers="$poddir/onnxruntime.xcframework/ios-arm64/onnxruntime.framework/Headers"
test -f "$headers/onnxruntime_c_api.h"
cp "$headers/"*.h "$poddir/Headers/"
# Keep the original CocoaPods build and link settings, only use local files.
curl --fail --show-error --silent --location --retry 3 "https://cdn.cocoapods.org/Specs/3/a/a/onnxruntime-c/$version/onnxruntime-c.podspec.json" -o "$work/spec.json"
python3 - "$work/spec.json" "$poddir/onnxruntime-c.podspec.json" <<'PYSPEC'
import json,sys
with open(sys.argv[1]) as f: s=json.load(f)
assert s['name']=='onnxruntime-c' and s['version']=='1.20.0'
s['source']={'http':'file:///dev/null'}
with open(sys.argv[2],'w') as f: json.dump(s,f,indent=2)
print('Prepared local ONNX Runtime C pod 1.20.0')
PYSPEC
# Include licensing files when present in the official NuGet archive.
python3 - "$work/ort.nupkg" "$poddir" <<'PYLICENSE'
import zipfile,pathlib,sys
with zipfile.ZipFile(sys.argv[1]) as z:
 for n in z.namelist():
  if '/' not in n and n.lower().startswith(('license','thirdpartynotice')):
   (pathlib.Path(sys.argv[2])/n).write_bytes(z.read(n))
PYLICENSE
