"""Read-only multipart RAR (.partN.rar) through the system libarchive readers.

Fixtures are the independent libarchive v3.7.4 test corpus volumes (see
tests/fixtures/rar-multipart/provenance.json). Nothing here encodes RAR: hostile
cases only copy, truncate, flip, rename or reorder upstream volumes, or rewrite a
header flag with its CRC recomputed.
"""
import ctypes as C, hashlib, io, json, os, shutil, struct, sys, tarfile, tempfile, unittest, zlib
from pathlib import Path
import test_engine
from test_engine import LIB, Limits, PROGRESS

FIX = Path(__file__).parent / 'fixtures/rar-multipart'
META = C.CFUNCTYPE(None, C.c_void_p, C.c_char_p, C.c_int64, C.c_double, C.c_char_p, C.c_int, C.c_int64, C.c_int64, C.c_int64)
LIB.arkiv_rar_volumes_open.argtypes = [C.c_char_p, C.c_uint64, Limits, C.c_void_p, C.POINTER(C.c_void_p), C.c_char_p, C.c_size_t]
LIB.arkiv_rar_volumes_decode.argtypes = [C.c_void_p, C.c_char_p, Limits, C.c_void_p, PROGRESS, C.c_void_p, META, C.c_void_p, C.c_char_p, C.c_size_t]
LIB.arkiv_volumes_free.argtypes = [C.c_void_p]
LIB.arkiv_volumes_count.argtypes = [C.c_void_p]
LIB.arkiv_volumes_count.restype = C.c_uint
LIB.arkiv_volumes_size.argtypes = [C.c_void_p]
LIB.arkiv_volumes_size.restype = C.c_uint64
LIB.arkiv_rar_volume_name.argtypes = [C.c_char_p]
LIB.arkiv_rar_volume_candidate.argtypes = [C.c_char_p]
LIB.arkiv_test.argtypes = [C.c_char_p, C.c_char_p, Limits, C.c_void_p, PROGRESS, C.c_void_p, C.c_char_p, C.c_size_t]
LIB.arkiv_backend_version.restype = C.c_char_p

HTML_CRC = 0x5e05a663  # LibarchiveAddingTest*.html, 20,111 bytes (upstream expectation)
SETS = {
    'rar4-stored-single': (3, 1), 'rar4-stored-multiple': (6, 1), 'rar4-stored-tree': (10, 2),
    'rar5-compressed': (8, 2), 'rar4-compressed': (4, 4), 'rar5-solid': (4, 2),
}


def part(name, number):
    count, width = SETS[name]
    return f'{name}.part{number:0{width}d}.rar'


def crc(data):
    return zlib.crc32(data) & 0xffffffff


class MultipartRARTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name).resolve()
        self.private = self.root / 'private'
        self.private.mkdir(mode=0o700)
        self.token = LIB.arkiv_cancel_new()
        self.limits = Limits(100000, 20 << 30)

    def tearDown(self):
        LIB.arkiv_cancel_free(self.token)
        self.temp.cleanup()

    def copy(self, name):
        for number in range(1, SETS[name][0] + 1):
            shutil.copyfile(FIX / part(name, number), self.root / part(name, number))

    def open(self, name, number=1, limit=20 << 30, path=None):
        handle, error = C.c_void_p(), C.create_string_buffer(1024)
        target = path or self.root / part(name, number)
        code = LIB.arkiv_rar_volumes_open(bytes(target), limit, self.limits, self.token, C.byref(handle), error, len(error))
        if code:
            self.assertFalse(handle, 'a failed open retains nothing')
        return code, handle, error.value.decode()

    def decode(self, handle, spool=True, progress=None):
        error, rows = C.create_string_buffer(1024), []
        output = self.private / 'contents.tar'

        @META
        def metadata(_, path, packed, mtime, method, encrypted, stored, mode, attributes):
            rows.append((path.decode(), packed, method and method.decode(), encrypted, stored, mode))
        code = LIB.arkiv_rar_volumes_decode(handle, bytes(output) if spool else None, self.limits, self.token,
                                            PROGRESS(progress or (lambda *a: None)), None, metadata, None, error, len(error))
        if code not in (0, 11):
            self.assertFalse(output.exists(), 'failure publishes no spool')
        return code, rows, error.value.decode()

    def complete(self, name, number=1):
        code, handle, message = self.open(name, number)
        self.assertEqual(code, 0, message)
        try:
            self.assertEqual(LIB.arkiv_volumes_count(handle), SETS[name][0])
            self.assertEqual(LIB.arkiv_volumes_size(handle), sum((FIX / part(name, n)).stat().st_size for n in range(1, SETS[name][0] + 1)))
            self.assertEqual(self.decode(handle, spool=False)[0], 0)
            code, rows, message = self.decode(handle)
            self.assertEqual(code, 0, message)
        finally:
            LIB.arkiv_volumes_free(handle)
        with tarfile.open(self.private / 'contents.tar') as tar:
            members = {m.name: (m, tar.extractfile(m).read() if m.isfile() else None) for m in tar.getmembers()}
        (self.private / 'contents.tar').unlink()
        return members, rows

    def test_fixture_provenance(self):
        provenance = json.loads((FIX / 'provenance.json').read_text())
        self.assertEqual(len(provenance), sum(count for count, _ in SETS.values()))
        for name, info in provenance.items():
            self.assertEqual(info['tag'], 'v3.7.4')
            self.assertEqual(hashlib.sha256((FIX / name).read_bytes()).hexdigest(), info['sha256'], name)

    def test_names_and_volume_candidates(self):
        for name, expected in [('a.part1.rar', 1), ('A.PART0001.RAR', 1), ('a.b.part12.Rar', 1), ('a.rar', 0), ('a.r00', 0),
                               ('a.part.rar', 0), ('a.part12345.rar', 0), ('a.part1.rar.txt', 0), ('part1.rar', 0), ('a.7z.001', 0)]:
            self.assertEqual(LIB.arkiv_rar_volume_name(bytes(self.root / name)), expected, name)
        self.assertEqual(LIB.arkiv_rar_volume_candidate(bytes(FIX / part('rar4-stored-single', 2))), 1)
        self.assertEqual(LIB.arkiv_rar_volume_candidate(bytes(FIX / part('rar5-compressed', 1))), 1)
        self.assertEqual(LIB.arkiv_rar_volume_candidate(bytes(FIX.parent / 'rar/rar4-stored.rar')), 0)
        self.assertEqual(LIB.arkiv_rar_volume_candidate(bytes(FIX.parent / 'rar/rar5-compressed.rar')), 0)
        self.assertEqual(LIB.arkiv_rar_volume_candidate(bytes(FIX.parent / 'basic.7z')), 0)

    def test_rar4_stored_sets_from_first_and_later_volumes(self):
        for name in ['rar4-stored-single', 'rar4-stored-multiple']:
            self.copy(name)
            for number in [1, 2, SETS[name][0]]:
                with self.subTest(name=name, number=number):
                    members, rows = self.complete(name, number)
                    files = {k: v for k, (m, v) in members.items() if m.isfile()}
                    self.assertTrue(files)
                    for data in files.values():
                        self.assertEqual((len(data), crc(data)), (20111, HTML_CRC))
                        self.assertTrue(data.endswith(b'<P STYLE="margin-bottom: 0in"><BR>\n</P>\n</BODY>\n</HTML>'))
                    self.assertEqual({r[2] for r in rows}, {'RAR4 m0'})
                    self.assertEqual({r[4] for r in rows}, {HTML_CRC})
                    self.assertEqual(sum(r[1] for r in rows), sum(v for v in [20111 * len(files)]))
        self.assertEqual(sorted(members), ['LibarchiveAddingTest.html', 'LibarchiveAddingTest2.html'])

    def test_rar4_stored_tree_links_and_directories(self):
        self.copy('rar4-stored-tree')
        members, rows = self.complete('rar4-stored-tree', 7)
        files = sorted(k for k, (m, _) in members.items() if m.isfile())
        self.assertEqual(files, sorted(['testdir/LibarchiveAddingTest2.html', 'testdir/testsubdir/LibarchiveAddingTest2.html',
                                        'LibarchiveAddingTest2.html', 'testdir/LibarchiveAddingTest.html',
                                        'testdir/testsubdir/LibarchiveAddingTest.html', 'LibarchiveAddingTest.html']))
        for name in files:
            self.assertEqual(crc(members[name][1]), HTML_CRC, name)
        self.assertEqual(members['testsymlink'][0].linkname, 'testdir/LibarchiveAddingTest.html')
        self.assertEqual(members['testdir/testsymlink5'][0].linkname, 'testsubdir/LibarchiveAddingTest.html')
        self.assertTrue(members['testdir/testemptysubdir'][0].isdir() and members['testemptydir'][0].isdir())
        self.assertEqual(len(members), 16)
        directory = [r for r in rows if r[0] == 'testemptydir'][0]
        self.assertEqual((directory[1], directory[2], directory[4]), (-1, None, -1), 'directories invent no packed size, method or CRC')

    def test_rar5_compressed_set(self):
        self.copy('rar5-compressed')
        for number in [1, 5, 8]:
            members, rows = self.complete('rar5-compressed', number)
            prefix = 'home/antek/temp/build/unrar5/libarchive/bin/'
            self.assertEqual(sorted(members), [prefix + 'bsdcat_test', prefix + 'bsdtar_test'])
            self.assertEqual((len(members[prefix + 'bsdcat_test'][1]), crc(members[prefix + 'bsdcat_test'][1])), (144608, 0x35277473))
            self.assertEqual((len(members[prefix + 'bsdtar_test'][1]), crc(members[prefix + 'bsdtar_test'][1])), (365672, 0xe59665f8))
            self.assertEqual({r[2] for r in rows}, {'RAR5 m5'})
            self.assertEqual([r[4] for r in rows], [0x35277473, 0xe59665f8])

    def test_rar4_compressed_ppmd_lzss_set(self):
        """241,647,978-byte PPMd/LZSS file split over four volumes plus a symlink and folders.
        Linux libarchive 3.7.2 has a known RAR4 LZSS defect (tests/test_rar.py's large fixture fails
        there too); macOS must decode it completely, which is the shipping evidence."""
        self.copy('rar4-compressed')
        code, handle, message = self.open('rar4-compressed', 3)
        self.assertEqual(code, 0, message)
        try:
            code, rows, message = self.decode(handle, spool=False)
        finally:
            LIB.arkiv_volumes_free(handle)
        version = LIB.arkiv_backend_version().decode()
        print(f'\nrar4-compressed multipart with {version}: result {code} {message}', file=sys.stderr)
        if sys.platform == 'darwin':
            self.assertEqual(code, 0, f'{version}: {message}')
            self.assertEqual([r[0] for r in rows], ['ppmd_lzss_conversion_test.txt', 'LibarchiveAddingTest.html', 'testlink',
                                                    'testdir/test.txt', 'testdir/LibarchiveAddingTest.html', 'testdir', 'testemptydir'])
            self.assertEqual(rows[0][4], 0xf72b4477)
            members, _ = self.complete('rar4-compressed', 1)
            self.assertEqual(members['testlink'][0].linkname, 'LibarchiveAddingTest.html')
            self.assertEqual(members['testdir/test.txt'][1], b'test text document\r\n')
            self.assertEqual(crc(members['testdir/LibarchiveAddingTest.html'][1]), HTML_CRC)
            self.assertEqual(members['ppmd_lzss_conversion_test.txt'][0].size, 241647978)
            self.assertTrue(members['ppmd_lzss_conversion_test.txt'][1].endswith(b'gin-bottom: 0in"><BR>\n</P>\n</BODY>\n</HTML>'))
        else:
            self.assertIn(code, (0, 7), message)

    def test_missing_first_middle_and_final_volumes(self):
        name = 'rar4-stored-tree'
        for missing, opened, expected in [(1, 4, 'Missing first volume: rar4-stored-tree.part01.rar'),
                                          (5, 2, 'Missing volume: rar4-stored-tree.part05.rar'),
                                          (10, 3, 'Missing volume: rar4-stored-tree.part10.rar (the set continues after rar4-stored-tree.part09.rar)')]:
            with self.subTest(missing=missing):
                self.copy(name)
                (self.root / part(name, missing)).unlink()
                code, _, message = self.open(name, opened)
                self.assertEqual((code, message), (10, expected))
        self.copy('rar5-compressed')
        (self.root / part('rar5-compressed', 8)).unlink()
        self.assertEqual(self.open('rar5-compressed', 1)[:3:2], (10, 'Missing volume: rar5-compressed.part08.rar (the set continues after rar5-compressed.part07.rar)'))

    def test_corrupt_truncated_and_mixed_volumes(self):
        name = 'rar4-stored-single'
        middle = self.root / part(name, 2)
        cases = []
        raw = (FIX / part(name, 2)).read_bytes()
        flipped = bytearray(raw); flipped[3000] ^= 1; cases.append(('payload', bytes(flipped), 0, 7))
        header = bytearray(raw); header[30] ^= 1; cases.append(('header', bytes(header), 6, None))
        cases.append(('truncated', raw[:-9], 6, None))
        cases.append(('signature only', raw[:7], 6, None))
        cases.append(('other set', (FIX / part('rar4-stored-multiple', 2)).read_bytes(), 6, None))
        cases.append(('first volume again', (FIX / part(name, 1)).read_bytes(), 6, None))
        cases.append(('RAR5 volume', (FIX / part('rar5-compressed', 2)).read_bytes(), 6, None))
        cases.append(('not RAR', b'x' * len(raw), 6, None))
        for label, data, open_code, decode_code in cases:
            with self.subTest(label=label):
                self.copy(name)
                middle.write_bytes(data)
                code, handle, message = self.open(name, 1)
                self.assertEqual(code, open_code, message)
                if code:
                    self.assertIn(part(name, 2), message)
                    continue
                try:
                    self.assertEqual(self.decode(handle)[0], decode_code)
                    self.assertEqual(self.decode(handle, spool=False)[0], decode_code)
                finally:
                    LIB.arkiv_volumes_free(handle)
        self.copy(name)
        final = self.root / part(name, 3)
        final.write_bytes(final.read_bytes()[:-30])
        self.assertEqual(self.open(name, 1)[0], 6)

    def test_reordered_extra_and_ambiguous_volumes(self):
        name = 'rar4-stored-multiple'
        self.copy(name)
        a, b = self.root / part(name, 4), self.root / part(name, 5)
        data = a.read_bytes(); a.write_bytes(b.read_bytes()); b.write_bytes(data)
        code, _, message = self.open(name, 1)
        self.assertEqual(code, 6)
        self.assertIn('out of order', message)
        self.copy('rar4-stored-single')
        shutil.copyfile(FIX / part('rar4-stored-single', 3), self.root / 'rar4-stored-single.part4.rar')
        code, _, message = self.open('rar4-stored-single', 1)
        self.assertEqual(code, 8)
        self.assertIn('later volumes are present', message)
        (self.root / 'rar4-stored-single.part4.rar').unlink()
        # Case aliases can only coexist on a case-sensitive filesystem; on
        # case-insensitive APFS they name the existing volume itself.
        case_sensitive = not (self.root / 'RAR4-STORED-SINGLE.PART1.RAR').exists()
        aliases = ['rar4-stored-single.part01.rar', 'rar4-stored-single.part0.rar']
        if case_sensitive:
            aliases += ['RAR4-stored-single.part2.rar', 'rar4-stored-single.part2.RAR']
        for alias in aliases:
            with self.subTest(alias=alias):
                shutil.copyfile(FIX / part('rar4-stored-single', 2), self.root / alias)
                self.assertEqual(self.open('rar4-stored-single', 1)[0], 8)
                (self.root / alias).unlink()
        (self.root / 'rar4-stored-single.part2.rar.txt').write_bytes(b'unrelated')
        (self.root / 'rar4-stored-single.part2.rev').write_bytes(b'unrelated recovery volume')
        self.assertEqual(self.open('rar4-stored-single', 1)[0], 0)

    def test_solid_legacy_numbering_and_encryption_reject(self):
        self.copy('rar5-solid')
        code, _, message = self.open('rar5-solid', 2)
        self.assertEqual(code, 8)
        self.assertIn('unsupported RAR feature', message)
        name = 'rar4-stored-single'
        for flag in (0x10, 0x80, 0x08):
            with self.subTest(flag=flag):
                self.copy(name)
                first = self.root / part(name, 1)
                raw = bytearray(first.read_bytes())
                flags = struct.unpack_from('<H', raw, 10)[0] ^ flag
                struct.pack_into('<H', raw, 10, flags)
                struct.pack_into('<H', raw, 7, zlib.crc32(raw[9:20]) & 0xffff)
                first.write_bytes(raw)
                self.assertEqual(self.open(name, 1)[0], 8)
        self.copy(name)
        first = self.root / part(name, 1)
        raw = bytearray(first.read_bytes())
        struct.pack_into('<H', raw, 23, struct.unpack_from('<H', raw, 23)[0] | 4)  # file data encryption
        struct.pack_into('<H', raw, 20, zlib.crc32(raw[22:20 + 67]) & 0xffff)
        first.write_bytes(raw)
        self.assertEqual(self.open(name, 1)[0], 8)

    def test_links_identity_and_budgets(self):
        name = 'rar4-stored-single'
        self.copy(name)
        second = self.root / part(name, 2)
        second.unlink(); second.symlink_to(FIX / part(name, 2))
        self.assertEqual(self.open(name, 1)[0], 1)
        second.unlink(); shutil.copyfile(FIX / part(name, 2), second)
        os.link(second, self.root / 'hardlink')
        self.assertEqual(self.open(name, 1)[0], 1)
        (self.root / 'hardlink').unlink()
        self.assertEqual(self.open(name, 1, limit=10000)[0], 8)
        self.limits = Limits(100000, 20000)
        self.assertEqual(self.open(name, 1)[0], 8)
        self.limits = Limits(1, 20 << 30)
        self.copy('rar4-stored-multiple')
        self.assertEqual(self.open('rar4-stored-multiple', 1)[0], 8)
        self.limits = Limits(100000, 20 << 30)
        link = self.root / 'linked'
        link.symlink_to(self.root, target_is_directory=True)
        self.assertEqual(self.open(name, path=link / part(name, 1))[0], 1)

    def test_changed_source_and_cancellation_publish_nothing(self):
        name = 'rar4-stored-tree'
        self.copy(name)
        code, handle, message = self.open(name, 1)
        self.assertEqual(code, 0, message)
        try:
            victim = self.root / part(name, 6)
            def replace(*args):
                replacement = self.root / 'replacement'
                replacement.write_bytes(victim.read_bytes()); replacement.replace(victim)
            self.assertNotIn(self.decode(handle, progress=replace)[0], (0, 11))
            self.assertNotEqual(self.decode(handle)[0], 0, 'a replaced volume stays rejected')
        finally:
            LIB.arkiv_volumes_free(handle)
        self.copy(name)
        code, handle, _ = self.open(name, 1)
        try:
            self.assertEqual(self.decode(handle, progress=lambda *a: LIB.arkiv_cancel_set(self.token))[0], 2)
            self.assertEqual(self.decode(handle, spool=False)[0], 2)
        finally:
            LIB.arkiv_volumes_free(handle)
        self.assertEqual(list(self.private.iterdir()), [])
        for number in range(1, 11):
            self.assertEqual((self.root / part(name, number)).read_bytes(), (FIX / part(name, number)).read_bytes(), 'volumes are read-only')

    def test_single_volume_policy_is_unchanged(self):
        """A lone volume through the ordinary single-archive path still reports Missing Volume."""
        for path in [FIX / part('rar4-stored-single', 1), FIX / part('rar5-compressed', 2), FIX.parent / 'rar/rar4-volume.rar']:
            error = C.create_string_buffer(256)
            self.assertEqual(LIB.arkiv_test(bytes(path), None, self.limits, self.token, PROGRESS(lambda *a: None), None, error, 256), 10)


if __name__ == '__main__':
    unittest.main()
