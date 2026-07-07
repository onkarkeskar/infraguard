# PyInstaller spec to package the Endpoint Management Server into ONE Windows .exe.
#
# Build (on a Windows machine with the requirements installed):
#     pip install -r requirements.txt
#     pyinstaller server.spec
#
# Output: dist\EndpointServer.exe  (no Python required on the target server)
#
# uvicorn, fastapi and pydantic load several submodules dynamically, which
# PyInstaller cannot detect by static analysis - so we collect them explicitly.

from PyInstaller.utils.hooks import collect_submodules

hidden = []
for pkg in ("uvicorn", "fastapi", "pydantic", "anyio", "sqlalchemy"):
    hidden += collect_submodules(pkg)

block_cipher = None

a = Analysis(
    ["run_server.py"],
    pathex=["."],
    binaries=[],
    datas=[],
    hiddenimports=hidden,
    hookspath=[],
    runtime_hooks=[],
    excludes=[],
    cipher=block_cipher,
)

pyz = PYZ(a.pure, a.zipped_data, cipher=block_cipher)

exe = EXE(
    pyz,
    a.scripts,
    a.binaries,
    a.zipfiles,
    a.datas,
    name="EndpointServer",
    debug=False,
    strip=False,
    upx=False,
    console=True,          # console window shows logs; the installer can run it as a service
    onefile=True,
)
