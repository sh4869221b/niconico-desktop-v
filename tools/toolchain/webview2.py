"""Prepare only Microsoft's pinned Win32 WebView2 headers and x64 loader."""

from argparse import ArgumentParser
from hashlib import sha256
from io import BytesIO
from pathlib import Path
from urllib.request import urlopen
from zipfile import ZipFile

VERSION = '1.0.3856.49'
URL = f'https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/{VERSION}/microsoft.web.webview2.{VERSION}.nupkg'
PACKAGE_SHA = 'bc0f76eb911b569838dc4aa8f8d325269b966bedb592863d26211aef3a099f1a'


def prepare(output, archive):
    if archive:
        data = archive.read_bytes()
    else:
        with urlopen(URL, timeout=60) as response:
            data = response.read()
    if sha256(data).hexdigest() != PACKAGE_SHA:
        raise ValueError('Unexpected Microsoft WebView2 SDK package SHA-256')

    include = Path(__file__).resolve().parents[2] / '.toolchain/webview2/include'
    include.mkdir(parents=True, exist_ok=True)
    output.mkdir(parents=True, exist_ok=True)
    with ZipFile(BytesIO(data)) as package:
        (include / 'WebView2.h').write_bytes(package.read('build/native/include/WebView2.h'))
        (output / 'WebView2Loader.dll').write_bytes(package.read('build/native/x64/WebView2Loader.dll'))
    print(f'Prepared Microsoft WebView2 SDK {VERSION} and x64 loader')


if __name__ == '__main__':
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True, help='directory for the x64 executable')
    parser.add_argument('--archive', type=Path)
    args = parser.parse_args()
    prepare(args.output, args.archive)
