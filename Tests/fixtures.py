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

# Synthetic resource tree only. Never bundle a third-party resource pack.
tga = bytearray(18)
tga[2] = 10
tga[12:18] = bytes([2, 0, 4, 0, 32, 40])
tga += bytes([131, 10, 30, 220, 255, 131, 60, 210, 5, 255])
with zipfile.ZipFile(folder / "layered.mcpack", "w", zipfile.ZIP_DEFLATED) as archive:
    archive.comment = b"fixture with a ZIP comment"
    archive.writestr("Root/textures/blocks/stone.png", png)
    archive.writestr("Root/textures/blocks/maps/motion.tga", tga)
    archive.writestr("Root/textures/terrain_texture.json",
                     '{"texture_data":{"grass_side":{"textures":"textures/blocks/maps/fringe"}}}')
    archive.writestr("Root/textures/blocks/maps/fringe.png", png)
    archive.writestr("Root/textures/blocks/log_oak_top.png", png)
    archive.writestr("Root/subpacks/Normalmaps/textures/blocks/stone.texture_set.json",
                     '{"minecraft:texture_set":{"color":"./maps/motion","normal":[127,128,255],'
                     '"metalness_emissive_roughness":"#203040","metalness_emissive_roughness_subsurface":"unused"}}')
    archive.writestr("Root/subpacks/Heightmaps/textures/blocks/stone.texture_set.json",
                     '{"minecraft:texture_set":{"color":"stone","heightmap":177}}')
    for i in range(8790 - len(archive.filelist)):
        archive.writestr(f"Root/unused/{i}.txt", b"ignored", zipfile.ZIP_STORED)
with zipfile.ZipFile(folder / "stored.mcpack", "w") as archive:
    archive.writestr("textures/blocks/stone.png", png)
with zipfile.ZipFile(folder / "flipbook.mcpack", "w") as archive:
    archive.writestr("textures/blocks/replacement.png", png)
    # All five PNG filters and a split zlib payload. The map's transparent
    # bytes are independent numeric values and must survive unchanged.
    pixel = bytes([7, 89, 176, 0])
    rows = [pixel * 16, pixel + bytes(60), bytes(64),
            bytes(v - v // 2 for v in pixel) + bytes(60), bytes(64)]
    encoded = zlib.compress(b"".join(bytes([y % 5]) + rows[y % 5] for y in range(16)))
    numerical = png[:33] + chunk(b"IDAT", encoded[:9]) + chunk(b"IDAT", encoded[9:])
    archive.writestr("textures/blocks/channels.png", numerical + chunk(b"IEND", b""))
    archive.writestr("textures/blocks/replacement.texture_set.json",
                     '{"minecraft:texture_set":{"metalness_emissive_roughness":"channels"}}')
    archive.writestr("textures/blocks/ripples.tga", tga)
    archive.writestr("textures/terrain_texture.json",
                     '{"texture_data":{"stone":{"textures":[{"path":"textures/blocks/replacement.png"}]}}}')
    archive.writestr("textures/flipbook_textures.json",
                     '[{"flipbook_texture":"textures/blocks/ripples","atlas_tile":"water_still",'
                     '"ticks_per_frame":3,"frames":[1,0,0],"blend_frames":true},'
                     '{"flipbook_texture":"missing","atlas_tile":"stone"}]')
corrupt = bytearray((folder / "stored.mcpack").read_bytes())
corrupt[corrupt.index(png) + 12] ^= 1
(folder / "crc.mcpack").write_bytes(corrupt)
with zipfile.ZipFile(folder / "ratio.mcpack", "w", zipfile.ZIP_DEFLATED) as archive:
    archive.writestr("textures/blocks/stone.png", b"x" * 1048576)
with zipfile.ZipFile(folder / "link.mcpack", "w") as archive:
    info = zipfile.ZipInfo("textures/blocks/stone.png")
    info.create_system = 3
    info.external_attr = 0o120777 << 16
    archive.writestr(info, png)
with zipfile.ZipFile(folder / "duplicate.mcpack", "w") as archive:
    for name in ["Stone.png", "stone.png"]:
        archive.writestr("textures/blocks/" + name, png)
with zipfile.ZipFile(folder / "escape.mcpack", "w") as archive:
    archive.writestr("textures/blocks/stone.texture_set.json",
                     '{"minecraft:texture_set":{"color":"../../outside"}}')
    archive.writestr("textures/blocks/dirt.png", png)
