"""Read the DLL search flags and imports of an x64 Windows program without running it."""
from pathlib import Path
import struct
import sys

SYSTEM32_ONLY = 0x800
IMPORT, LOAD_CONFIG, DELAY_IMPORT = 1, 10, 13


class Image:
    def __init__(self, data):
        self.data = data
        try:
            header, = struct.unpack_from("<I", data, 60)
            machine, sections = struct.unpack_from("<HH", data, header + 4)
            optional_size, = struct.unpack_from("<H", data, header + 20)
            optional = header + 24
            magic, = struct.unpack_from("<H", data, optional)
            if data[:2] != b"MZ" or data[header:header + 4] != b"PE\0\0" or machine != 0x8664 or magic != 0x20B:
                raise ValueError("Expected an x64 Windows program")
            count, = struct.unpack_from("<I", data, optional + 108)
            self.directories = [struct.unpack_from("<II", data, optional + 112 + 8 * i) for i in range(min(count, 16))]
            self.sections = [struct.unpack_from("<IIII", data, optional + optional_size + 40 * i + 8)
                             for i in range(sections)]
        except struct.error as error:
            raise ValueError("Truncated Windows program") from error

    def offset(self, address):
        for _, start, size, position in self.sections:
            if start <= address < start + size:
                return position + address - start
        raise ValueError(f"Address outside the program: {address:#x}")

    def directory(self, index):
        return self.directories[index][0] if index < len(self.directories) else 0

    def dependent_load_flags(self):
        address = self.directory(LOAD_CONFIG)
        if not address:
            return 0
        start = self.offset(address)
        # DependentLoadFlags is the 16-bit field at 0x4E of IMAGE_LOAD_CONFIG_DIRECTORY64.
        size, = struct.unpack_from("<I", self.data, start)
        return struct.unpack_from("<H", self.data, start + 0x4E)[0] if size >= 0x50 else 0

    def names(self, index, stride, field):
        address = self.directory(index)
        found = []
        while address:
            row = self.data[self.offset(address):][:stride]
            if len(row) < stride:
                raise ValueError("Truncated import table")
            name, = struct.unpack_from("<I", row, field)
            if not name:
                break
            start = self.offset(name)
            found.append(self.data[start:self.data.index(b"\0", start)].decode("ascii"))
            address += stride
        return found

    def imports(self):
        return self.names(IMPORT, 20, 12)

    def delay_imports(self):
        return self.names(DELAY_IMPORT, 32, 4)


def require_system32_imports(path):
    """A DLL planted beside a downloaded Setup must never be loaded in place of the Windows one."""
    flags = Image(Path(path).read_bytes()).dependent_load_flags()
    if flags != SYSTEM32_ONLY:
        raise ValueError(f"{Path(path).name} searches its own folder for DLLs (DependentLoadFlags {flags:#x})")


if __name__ == "__main__":
    image = Image(Path(sys.argv[1]).read_bytes())
    print(f"DependentLoadFlags {image.dependent_load_flags():#x}")
    print("imports", *image.imports())
    print("delay imports", *image.delay_imports())
