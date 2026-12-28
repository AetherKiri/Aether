"""Writable, independent file copies for native Ren'Py runtime staging."""
import ctypes
import os
from pathlib import Path
import shutil
import stat
import sys


def clone(source, destination):
    """Use APFS copy-on-write where possible and honor shutil.copytree's API."""
    cloned = False
    if sys.platform == "darwin":
        clonefile = ctypes.CDLL(None).clonefile
        clonefile.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_int]
        clonefile.restype = ctypes.c_int
        cloned = clonefile(os.fsencode(source), os.fsencode(destination), 0) == 0
    if not cloned:
        shutil.copy2(source, destination)
    Path(destination).chmod(stat.S_IMODE(os.stat(source).st_mode) | stat.S_IWUSR)
    return destination
