"""Prepare only Microsoft's pinned Win32 WebView2 headers and x64 loader."""

from argparse import ArgumentParser
from hashlib import sha256
from io import BytesIO
from pathlib import Path
from urllib.request import urlopen
from zipfile import ZipFile

VERSION = '1.0.3856.49'
URL = f'https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/{VERSION}/microsoft.web.webview2.{VERSION}.nupkg'
HEADER_SHA = '0aff285e974278610e656649e26d68cfe8bb0a153a5bf636ebef3ac12ec07333'
LOADER_SHA = 'eb5335edeaa6f2122c044e82aab2351dc8c9b4e0fe5e578c71922fb61be285e7'
INCLUDE = Path(__file__).resolve().parents[2] / '.toolchain/webview2/include'
NOTICES = {'LICENSE.txt': '0af8f1b807512aae39c2ac1aa4d0cae65cabecb6fd554b8439a5162a0d6eca55', 'NOTICE.txt': '106423785c5b7eba0a8e61d1837f2132e9c828e20ad530f565d981c1df60dd90'}
PACKAGE_SHA = 'bc0f76eb911b569838dc4aa8f8d325269b966bedb592863d26211aef3a099f1a'


def prepare(output, archive):
    if archive:
        data = archive.read_bytes()
    else:
        with urlopen(URL, timeout=60) as response:
            data = response.read()
    if sha256(data).hexdigest() != PACKAGE_SHA:
        raise ValueError('Unexpected Microsoft WebView2 SDK package SHA-256')

    INCLUDE.mkdir(parents=True, exist_ok=True)
    output.mkdir(parents=True, exist_ok=True)
    with ZipFile(BytesIO(data)) as package:
        (INCLUDE / 'WebView2.h').write_bytes(package.read('build/native/include/WebView2.h'))
        (output / 'WebView2Loader.dll').write_bytes(package.read('build/native/x64/WebView2Loader.dll'))
        for name in NOTICES:
            (output / ('WebView2-' + name)).write_bytes(package.read(name))
    print(f'Prepared Microsoft WebView2 SDK {VERSION} and x64 loader')


def ensure(output):
    header = INCLUDE / 'WebView2.h'
    loader = output / 'WebView2Loader.dll'
    if header.is_file() and loader.is_file():
        if (sha256(header.read_bytes()).hexdigest() == HEADER_SHA
                and sha256(loader.read_bytes()).hexdigest() == LOADER_SHA
                and all(path.is_file() and sha256(path.read_bytes()).hexdigest() == NOTICES[name]
                        for name in NOTICES for path in [output / ('WebView2-' + name)])):
            return
    prepare(output, None)


if __name__ == '__main__':
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True, help='directory for the x64 executable')
    parser.add_argument('--archive', type=Path)
    args = parser.parse_args()
    prepare(args.output, args.archive)
