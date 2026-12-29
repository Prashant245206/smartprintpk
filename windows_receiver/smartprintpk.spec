# -*- mode: python ; coding: utf-8 -*-
from PyInstaller.utils.hooks import collect_data_files
from PyInstaller.utils.hooks import collect_dynamic_libs

datas = [('C:/Users/prash/Desktop/print/windows_receiver/assets', 'assets')]
binaries = []
datas += collect_data_files('pypdfium2')
binaries += collect_dynamic_libs('pypdfium2')


a = Analysis(
    ['run_receiver.py'],
    pathex=[],
    binaries=binaries,
    datas=datas,
    hiddenimports=['uvicorn.logging', 'uvicorn.loops.auto', 'uvicorn.protocols.http.h11_impl', 'uvicorn.lifespan.on', 'pystray._win32', 'qrcode', 'PIL.ImageTk', 'zeroconf._utils.ipaddress', 'zeroconf._handlers.answers', 'win32print', 'win32ui', 'win32gui', 'win32con'],
    hookspath=[],
    hooksconfig={},
    runtime_hooks=[],
    excludes=['matplotlib', 'numpy', 'pandas', 'scipy', 'cv2', 'PySide6', 'shiboken6', 'IPython', 'jupyter', 'tkinter.test', 'pytest'],
    noarchive=False,
    optimize=0,
)
pyz = PYZ(a.pure)

exe = EXE(
    pyz,
    a.scripts,
    [],
    exclude_binaries=True,
    name='smartprintpk',
    debug=False,
    bootloader_ignore_signals=False,
    strip=False,
    upx=False,
    console=False,
    disable_windowed_traceback=False,
    argv_emulation=False,
    target_arch=None,
    codesign_identity=None,
    entitlements_file=None,
    icon=['C:/Users/prash/Desktop/print/windows_receiver/assets/smartprintpk.ico'],
)
coll = COLLECT(
    exe,
    a.binaries,
    a.datas,
    strip=False,
    upx=False,
    upx_exclude=[],
    name='smartprintpk',
)
