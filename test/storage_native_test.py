"""Run against the storage helper from the target's application bundle."""
import os
from pathlib import Path
import subprocess
import sys
import time
import tempfile
import unittest

HELPER = sys.argv.pop(1)

def invoke(*args):
    return subprocess.run([HELPER, *map(str, args)], stdin=subprocess.DEVNULL, capture_output=True)

class StorageTests(unittest.TestCase):
    def test_inactive_uses_recursive_content_dates_and_excludes_empty_folders(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            cold = root / 'mixed' / 'archive'
            cold.mkdir(parents=True)
            old = int(time.time()) - 120 * 86400
            item = cold / 'old.txt'
            item.write_bytes(b'archive')
            os.utime(item, (old, old))
            (root / 'mixed' / 'new.txt').write_text('recent')
            (root / 'empty').mkdir()
            (root / 'zero').mkdir()
            (root / 'zero' / 'empty.txt').touch()
            result = invoke('inactive', root, old + 30 * 86400)
            self.assertEqual(result.returncode, 0, result.stderr)
            fields = result.stdout.split(b'\0')[:-1]
            records = {fields[i]: fields[i+1:i+6] for i in range(0, len(fields), 6)}
            self.assertEqual(set(records) - {b''}, {os.fsencode(cold)})
            record = records[os.fsencode(cold)]
            self.assertEqual(record[2:4], [b'7', str(old).encode()])
            listed = invoke('list-dated', cold, *[v.decode() for v in record[:2]])
            self.assertEqual(listed.returncode, 0, listed.stderr)
            self.assertEqual(listed.stdout.split(b'\0')[7], str(old).encode())
            self.assertNotEqual(invoke('list-dated', cold, 'wrong', 'id').returncode, 0)

    def test_inactive_cutoff_is_strict_and_includes_child_directory_changes(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            folder = root / 'alpha'
            child = folder / 'nested'
            child.mkdir(parents=True)
            file = child / 'item'
            file.write_bytes(b'abcd')
            cutoff = int(time.time()) - 86400
            def folders():
                result = invoke('inactive', root, cutoff)
                self.assertEqual(result.returncode, 0, result.stderr)
                return set(result.stdout.split(b'\0')[:-1:6])
            os.utime(file, (cutoff, cutoff))
            self.assertNotIn(os.fsencode(child), folders())
            os.utime(file, (cutoff-2, cutoff-2))
            self.assertIn(os.fsencode(child), folders())
            self.assertNotIn(os.fsencode(folder), folders())
            os.utime(child, (cutoff-1, cutoff-1))
            self.assertIn(os.fsencode(folder), folders())

    def test_recent_reports_direct_allocated_bytes_and_file_times(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            child = folder / 'nested'
            child.mkdir()
            now = int(time.time())
            old = folder / 'old'
            old.write_bytes(b'a' * 65536)
            os.utime(old, (now-8*86400, now-8*86400))
            new = child / 'new'
            new.write_bytes(b'b' * 32768)
            os.utime(new, (now-60, now-60))
            (folder / 'link').symlink_to(child)
            result = invoke('recent', folder, now)
            self.assertEqual(result.returncode, 0, result.stderr)
            fields = result.stdout.split(b'\0')[:-1]
            records = {fields[i]: fields[i+1:i+5] for i in range(0,len(fields),5)}
            self.assertEqual(int(records[os.fsencode(folder)][1]), 0)
            self.assertEqual(int(records[os.fsencode(child)][1]), new.stat().st_blocks * 512)
            self.assertEqual(int(records[os.fsencode(child)][2]), now-60)
            self.assertEqual(int(records[b''][3]), 0)
            self.assertEqual(len(records), 3)

    def test_recent_uses_allocated_blocks_and_counts_hard_links_once(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            now = int(time.time())
            sparse = folder / 'sparse'
            with sparse.open('wb') as handle:
                handle.seek(32 * 1024 * 1024)
                handle.write(b'x')
            os.link(sparse, folder / 'another-name')
            os.utime(sparse, (now - 7*86400, now - 7*86400))
            future = folder / 'future'
            future.write_bytes(b'y' * 65536)
            os.utime(future, (now + 86400, now + 86400))
            result = invoke('recent', folder, now)
            self.assertEqual(result.returncode, 0, result.stderr)
            fields = result.stdout.split(b'\0')
            allocated = sparse.stat().st_blocks * 512
            self.assertEqual(int(fields[1]), allocated + future.stat().st_blocks * 512)
            self.assertEqual(int(fields[2]), allocated)
            self.assertEqual(int(fields[3]), now - 7*86400)

    def test_analysis_candidates_follow_native_cleanup_policy(self):
        with tempfile.TemporaryDirectory(prefix="storage-analysis-", dir=Path.home()) as tmp:
            root = Path(tmp)
            child = root / "sample"
            child.mkdir()
            (child / "record").write_bytes(b"abc")
            st = root.stat()
            # This checkout is the fixture's home: root is protected, its child is eligible.
            result = subprocess.run([HELPER, "scan", str(root), str(st.st_dev), str(st.st_ino)],
                                    env=dict(os.environ, HOME=str(root)), input=b"", capture_output=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            fields = result.stdout.split(b"\0")[:-1]
            flags = {fields[i]: fields[i + 6] for i in range(0, len(fields), 7)}
            self.assertEqual(flags[os.fsencode(root)], b"0")
            self.assertEqual(flags[os.fsencode(child)], b"2")

    def test_logical_size_skips_link_targets(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp) / "folder"
            folder.mkdir()
            (folder / "data").write_bytes(b"12345")
            (folder / "cycle").symlink_to(folder)
            result = invoke("size", folder, folder.stat().st_dev, folder.stat().st_ino)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.split(b"\0")[0], b"5")

    def test_sparse_file_and_unreadable_subtree(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            file = folder / "sparse"
            with file.open("wb") as handle:
                handle.truncate(8 * 1024 * 1024)
            denied = folder / "denied"
            denied.mkdir()
            (denied / "hidden").write_text("hidden")
            denied.chmod(0)
            try:
                res = invoke("size", folder, folder.stat().st_dev, folder.stat().st_ino)
                self.assertEqual(res.returncode, 0, res.stderr)
                size, allocated, reason, _ = res.stdout.split(b"\0")
                self.assertEqual(int(size), 8 * 1024 * 1024)
                self.assertLess(int(allocated), int(size))
                self.assertTrue(reason)
                result = invoke('scan', folder, folder.stat().st_dev, folder.stat().st_ino)
                self.assertEqual(result.returncode, 0, result.stderr)
                fields = result.stdout.split(b'\0')[:-1]
                flags = {fields[i]: fields[i+6] for i in range(0, len(fields), 7)}
                self.assertEqual(flags[os.fsencode(denied)], b'1')
                self.assertEqual(flags[os.fsencode(folder)], b'3')
            finally:
                denied.chmod(0o700)

    def test_scan_reuses_identified_subtrees_and_rejects_a_replaced_identity(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            child = root / "child"
            child.mkdir()
            data = child / "bytes"
            data.write_bytes(b"abc")
            st = root.stat()
            def scan(frontier=b""):
                result = subprocess.run([HELPER, "scan", str(root), str(st.st_dev), str(st.st_ino)],
                                        input=frontier, capture_output=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                return result.stdout.split(b"\0")[:-1]
            first = scan()
            self.assertEqual(first[0], os.fsencode(child))
            self.assertEqual(first[3], b"3")
            data.write_bytes(b"abcde")
            frontier = first[:7]
            self.assertEqual(scan(b"\0".join(frontier) + b"\0")[3], b"3")
            frontier[2] = b"0"
            self.assertEqual(scan(b"\0".join(frontier) + b"\0")[-4], b"5")

    @unittest.skipUnless(sys.platform == "darwin", "macOS privacy locations")
    def test_personal_folder_is_skipped_until_explicit_access(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            private = root / "Documents"
            private.mkdir()
            (private / "record").write_bytes(b"private")
            env = dict(os.environ, HOME=str(root))
            def run(*args):
                return subprocess.run([HELPER, *map(str,args)], env=env, input=b"", capture_output=True)
            self.assertIn(b"locked-folder", run("list", root).stdout.split(b"\0"))
            self.assertEqual(run("list", private).returncode, 77)
            st = root.stat()
            result = run("scan", root, st.st_dev, st.st_ino)
            self.assertEqual(result.stdout.split(b"\0")[3], b"0")
            self.assertEqual(result.stdout.split(b"\0")[6], b"3", "root contains a locked child")
            self.assertNotIn(os.fsencode(private), result.stdout.split(b"\0"))
            self.assertIn(b"record", run("list", private, private).stdout.split(b"\0"))
            self.assertEqual(run("scan", root, st.st_dev, st.st_ino, private).stdout.split(b"\0")[-5], b"7")

    def test_replaced_file_survives_cleanup(self):
        with tempfile.TemporaryDirectory() as tmp:
            file = Path(tmp) / "original"
            file.write_text("old")
            old = file.stat()
            file.rename(file.with_suffix(".old"))
            file.write_text("replacement")
            res = invoke("trash", file, old.st_dev, old.st_ino)
            self.assertNotEqual(res.returncode, 0)
            self.assertIn(b"replaced", res.stderr)
            self.assertEqual(file.read_text(), "replacement")

    def test_folder_and_link_are_recoverable_without_modifying_target(self):
        with tempfile.TemporaryDirectory(prefix="desktop-storage-test-", dir=Path.home()) as tmp:
            root = Path(tmp)
            target = root / "keep"
            target.write_bytes(b"keep")
            folder = root / (root.name + "-folder")
            folder.mkdir()
            (folder / "nested").write_text("nested")
            link = root / (root.name + "-link")
            link.symlink_to(target)
            for item in (link, folder):
                st = item.lstat()
                result = invoke("trash", item, st.st_dev, st.st_ino)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertFalse(os.path.lexists(item))
                self.assertEqual(target.read_bytes(), b"keep")
                if sys.platform == "darwin":
                    (Path.home() / ".Trash" / item.name).rename(item)
                else:
                    restored = subprocess.run(["gio", "trash", "--restore", "trash:///" + item.name], capture_output=True)
                    self.assertEqual(restored.returncode, 0, restored.stderr)
            self.assertTrue(link.is_symlink())
            self.assertEqual((folder / "nested").read_text(), "nested")

    def test_unavailable_trash_preserves_source(self):
        with tempfile.TemporaryDirectory(prefix="desktop-storage-test-", dir=Path.home()) as tmp:
            folder = Path(tmp)
            item = folder / "payload"
            item.write_text("preserve")
            st = item.stat()
            folder.chmod(0o500)
            try:
                result = invoke("trash", item, st.st_dev, st.st_ino)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(item.read_text(), "preserve")
            finally:
                folder.chmod(0o700)

    def test_root_is_in_volume_picker_and_protected(self):
        self.assertIn(b"/", invoke("volumes").stdout.split(b"\0"))
        self.assertGreater(int(invoke("space", "/").stdout.split(b"\0")[0]), 0)
        # Verify eligibility from the listing without requesting a trash operation.
        fields = invoke("list", "/").stdout.split(b"\0")[:-1]
        rows = dict((fields[i], fields[i+6]) for i in range(0,len(fields),7))
        self.assertEqual(rows[b"usr"], b"no")

if __name__ == "__main__":
    unittest.main()
