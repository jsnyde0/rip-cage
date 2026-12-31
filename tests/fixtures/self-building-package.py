# A PEP 517 build backend that builds the package it lies in and needs nothing
# installed. tests/test-git-parent-pins-live.sh copies it into each scratch
# package as be.py, so uv can build one with no network. The package's name comes
# from its pyproject.toml.
import os
import re
import zipfile

NAME = re.search(r'^name = "(.*)"', open("pyproject.toml").read(), re.M).group(1)
INFO = NAME + "-1.0.dist-info"


def _wheel(directory, files):
    files[INFO + "/METADATA"] = f"Metadata-Version: 2.1\nName: {NAME}\nVersion: 1.0\n"
    files[INFO + "/WHEEL"] = "Wheel-Version: 1.0\nGenerator: be\nRoot-Is-Purelib: true\nTag: py3-none-any\n"
    files[INFO + "/RECORD"] = "".join(f + ",,\n" for f in files) + INFO + "/RECORD,,\n"
    wheel = NAME + "-1.0-py3-none-any.whl"
    with zipfile.ZipFile(os.path.join(directory, wheel), "w") as z:
        for path, text in files.items():
            z.writestr(path, text)
    return wheel


def build_wheel(wheel_directory, config_settings=None, metadata_directory=None):
    return _wheel(wheel_directory, {NAME + "/__init__.py": "v = 1\n"})


def build_editable(wheel_directory, config_settings=None, metadata_directory=None):
    return _wheel(wheel_directory, {NAME + ".pth": os.getcwd() + "\n"})
