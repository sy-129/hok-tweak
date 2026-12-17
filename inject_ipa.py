#!/usr/bin/env python3
"""inject_ipa.py — 把 dylib 注入王者荣耀砸壳 IPA，输出可自签的 hacked.ipa
用法：
  python3 inject_ipa.py <砸壳.ipa> <SwiftNetworkExt.dylib> <out.ipa>

做的事：
  1) 读 Payload/smoba.app/Frameworks/UnityFramework.framework/UnityFramework
  2) 在其 load commands 末尾追加一条 LC_LOAD_DYLIB:
       @executable_path/Frameworks/libSwiftNetworkExt.dylib
  3) 把 dylib 放进 Payload/smoba.app/Frameworks/libSwiftNetworkExt.dylib
  4) 重新打包 IPA（其它条目原样复制，压缩方式沿用原条目）
  5) 校验 Mach-O 新 load command 已写入
然后用 Sideloadly / AltStore / 企业证书签名安装（Sideloadly 里无需再开 tweak injection）。
"""
import os
import struct
import sys
import zipfile

LC_LOAD_DYLIB = 0xC
LC_LOAD_WEAK_DYLIB = 0x80000018
LC_SEGMENT_64 = 0x19

MAIN_PATH = "Payload/smoba.app/Frameworks/UnityFramework.framework/UnityFramework"
DYLIB_NAME = "libSwiftNetworkExt.dylib"
DYLIB_UNDER = "Payload/smoba.app/Frameworks/" + DYLIB_NAME
DYLIB_INSTALL_PATH = "@executable_path/Frameworks/" + DYLIB_NAME


def align8(n):
    return (n + 7) & ~7


def add_load_dylib(data: bytearray, dylib_path: str, weak: bool = False) -> bytearray:
    magic = struct.unpack_from("<I", data, 0)[0]
    if magic != 0xFEEDFACF:
        raise SystemExit("not a 64-bit thin Mach-O (magic %#x)" % magic)
    ncmds, sizeofcmds = struct.unpack_from("<II", data, 16)
    end = 32 + sizeofcmds

    # 找第一个 section 的文件偏移，检查 load commands 后面还有没有空间
    off = 32
    min_sect = None
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, off)
        if cmd == LC_SEGMENT_64:
            nsects = struct.unpack_from("<I", data, off + 64)[0]
            for s in range(nsects):
                so = off + 72 + s * 80
                sect_off = struct.unpack_from("<I", data, so + 48)[0]
                if sect_off > 0 and (min_sect is None or sect_off < min_sect):
                    min_sect = sect_off
        off += cmdsize

    name = dylib_path.encode() + b"\x00"
    cmdsize = 24 + len(name)
    pad = align8(cmdsize) - cmdsize
    cmdsize += pad
    if min_sect is not None and end + cmdsize > min_sect:
        raise SystemExit(
            "no room for new load command: end=%#x new=%d first_section=%#x"
            % (end, cmdsize, min_sect)
        )

    cmd = struct.pack("<IIIIII", LC_LOAD_WEAK_DYLIB if weak else LC_LOAD_DYLIB,
                      cmdsize, 24, 0, 0, 0)
    blob = cmd + name + b"\x00" * pad
    if end + len(blob) > len(data):
        raise SystemExit("file too short")
    data[end:end + len(blob)] = blob
    struct.pack_into("<II", data, 16, ncmds + 1, sizeofcmds + cmdsize)
    return data


def verify(data: bytes):
    ncmds, sizeofcmds = struct.unpack_from("<II", data, 16)
    off = 32
    found = False
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, off)
        if cmd in (LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB) and cmdsize > 24:
            no = struct.unpack_from("<I", data, off + 8)[0]
            nm = data[off + no: off + cmdsize].split(b"\x00")[0].decode("utf-8", "ignore")
            if DYLIB_NAME in nm:
                found = True
        off += cmdsize
    return found


def main():
    if len(sys.argv) != 4:
        raise SystemExit("usage: inject_ipa.py <decrypted.ipa> <tweak.dylib> <out.ipa>")
    ipa, dylib, out = sys.argv[1:4]
    dylib_bytes = open(dylib, "rb").read()
    if dylib_bytes[:4] not in (b"\xcf\xfa\xed\xfe",):  # little-endian MH_MAGIC_64
        raise SystemExit("dylib is not a thin arm64 Mach-O")

    zin = zipfile.ZipFile(ipa)
    names = set(zin.namelist())
    if MAIN_PATH not in names:
        raise SystemExit("UnityFramework not found in ipa: " + MAIN_PATH)
    if DYLIB_UNDER in names:
        print("[!] ipa already contains", DYLIB_UNDER)
    uf = bytearray(zin.read(MAIN_PATH))
    print("[*] patching UnityFramework (%d bytes)..." % len(uf))
    add_load_dylib(uf, DYLIB_INSTALL_PATH)
    if not verify(uf):
        raise SystemExit("verify failed: LC_LOAD_DYLIB not found after patch")
    print("[+] injected LC_LOAD_DYLIB:", DYLIB_INSTALL_PATH)

    with zipfile.ZipFile(out, "w", allowZip64=True) as zout:
        for info in zin.infolist():
            if info.filename == MAIN_PATH:
                zi = zipfile.ZipInfo(info.filename, date_time=info.date_time)
                zi.compress_type = info.compress_type
                zi.external_attr = info.external_attr
                zout.writestr(zi, bytes(uf))
            elif info.filename == DYLIB_UNDER:
                continue  # will re-add below
            elif info.is_dir():
                continue
            else:
                zi = zipfile.ZipInfo(info.filename, date_time=info.date_time)
                zi.compress_type = info.compress_type
                zi.external_attr = info.external_attr
                with zin.open(info) as src, zout.open(zi, "w") as dst:
                    while True:
                        buf = src.read(8 << 20)
                        if not buf:
                            break
                        dst.write(buf)
        zi = zipfile.ZipInfo(DYLIB_UNDER, date_time=(2026, 1, 1, 0, 0, 0))
        zi.compress_type = zipfile.ZIP_DEFLATED
        zout.writestr(zi, dylib_bytes)
    print("[+] wrote", out)


if __name__ == "__main__":
    main()
