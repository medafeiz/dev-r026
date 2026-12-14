import struct
import sys
import zipfile
import zlib
from pathlib import Path

folder = Path(sys.argv[1])

def chunk(tag, body):
    return struct.pack(">I", len(body)) + tag + body + struct.pack(">I", zlib.crc32(tag + body))

png = b"\x89PNG\r\n\x1a\n"
png += chunk(b"IHDR", struct.pack(">IIBBBBB", 16, 16, 8, 6, 0, 0, 0))
png += chunk(b"IDAT", zlib.compress((b"\0" + bytes([123, 34, 91, 255]) * 16) * 16))
png += chunk(b"IEND", b"")
with zipfile.ZipFile(folder / "good.mcpack", "w", zipfile.ZIP_DEFLATED) as archive:
    archive.writestr("textures/blocks/stone.png", png)
    archive.writestr("textures/blocks/sample_mer.png", png)
    archive.writestr("textures/blocks/stone.texture_set.json",
                     '{"minecraft:texture_set":{"color":"stone","metalness_emissive_roughness":"sample_mer"}}')
with zipfile.ZipFile(folder / "bad.mcpack", "w") as archive:
    archive.writestr("../textures/blocks/stone.png", png)
