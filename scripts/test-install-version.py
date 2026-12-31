"""Exercise the real preflight and swap with disposable bundles, without Swift or launchd."""
import pathlib
import plistlib
import subprocess
import tempfile

source = pathlib.Path(__file__).with_name("build-app.sh").read_text()
prefix, rest = source.split('cd "$ROOT_DIR"', 1)
swap = rest[rest.index('if [[ "$NO_INSTALL" -eq 0 && "$INSTALL_ROOT"'):]
for current, candidate, allowed in [
    ("3.0.2", "2.9.0", False), ("3.0.10", "3.0.9", False),
    ("3.0.2", "3.0.2", True), ("3.0.2", "3.0.10", True),
    (None, "3.0.2", True), ("bad", "3.0.3", False),
    ("3.0.2", "3.0.3", False),  # another install wins during build
]:
    with tempfile.TemporaryDirectory() as tmp:
        root = pathlib.Path(tmp)
        script = root / "scripts/build-app.sh"
        script.parent.mkdir()
        (root / "VERSION").write_text(candidate)
        dest = root / "Applications/Zeus.app"
        def bundle(path, version):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(plistlib.dumps(dict(CFBundleShortVersionString=version)))
        info = dest / "Contents/Info.plist"
        if current:
            bundle(info, current)
        bundle(root / "build/Zeus.app/Contents/Info.plist", candidate)
        race = candidate == "3.0.3" and current == "3.0.2"
        inject = 'plutil -replace CFBundleShortVersionString -string 3.0.4 "$INSTALL_APP/Contents/Info.plist"\n' if race else ""
        script.write_text(prefix + '\ncodesign() { return 0; }\nlaunchctl() { return 1; }\n' + inject + swap)
        result = subprocess.run(["/bin/zsh", str(script)], capture_output=True, text=True,
                                env={"HOME": tmp, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"})
        assert (result.returncode == 0) == allowed, (current, candidate, result.stderr)
        expected = candidate if allowed else ("3.0.4" if race else current)
        assert plistlib.loads(info.read_bytes())["CFBundleShortVersionString"] == expected
print("7 installer cases passed")
