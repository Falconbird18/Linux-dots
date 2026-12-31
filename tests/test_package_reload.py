import os
from pathlib import Path
import subprocess
import tempfile
import unittest


REPO = Path(__file__).resolve().parents[1]


class PackageReloadSafetyTest(unittest.TestCase):
    def test_sync_installs_shared_app_without_pruning_boot_packages(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            manifest = root / "packages.conf"
            manifest.write_text("repo kitty\nlocal intel-ucode\n")
            tools = {
                "pacman": """case "$1" in
    -Qq)
        printf '%s\n' amd-ucode grub linux-lts mkinitcpio base-devel flatpak git mesa vulkan-intel vulkan-radeon
        if [ -f "$MOCK_ROOT/installed" ]; then echo kitty; fi
        ;;
    -Quq) printf '%s\n' kitty linux-lts base-devel vulkan-intel ;;
    *) exit 99 ;;
esac""",
                "sudo": """printf '%s\n' "$*" >> "$MOCK_ROOT/commands"
case "$*" in
    '-v') ;;
    'pacman -S --needed --noconfirm -- kitty') touch "$MOCK_ROOT/installed" ;;
    *) exit 99 ;;
esac""",
                "flatpak": """[ "$1" = list ]""",
                "yay": "exit 99",
            }
            for name, body in tools.items():
                executable = root / name
                executable.write_text(f"#!/bin/sh\n{body}\n")
                executable.chmod(0o755)

            env = dict(os.environ, PATH=f"{root}:{os.environ['PATH']}", MOCK_ROOT=directory)
            command = [REPO / "reload-packages.sh", "--device", "auto", "--config", manifest]
            commands = root / "commands"

            preview = subprocess.check_output([*command, "--dry-run"], env=env, text=True)
            self.assertIn("Install repository package kitty", preview)
            self.assertNotIn("Removal candidate (pacman)", preview)
            self.assertFalse(commands.exists())

            subprocess.run(command, env=env, capture_output=True, check=True)
            self.assertEqual(
                commands.read_text().splitlines(),
                ["-v", "pacman -S --needed --noconfirm -- kitty"],
            )
            subprocess.run([*command, "--check"], env=env, capture_output=True, check=True)
            retry = subprocess.check_output([*command, "--force", "--dry-run"], env=env, text=True)
            self.assertIn("Would run sudo pacman -S --needed --noconfirm -- kitty", retry)

            drivers = root / "drivers.conf"
            drivers.write_text("driver libva-mesa-driver\n")
            preview = subprocess.check_output(
                [*command, "--drivers", drivers, "--dry-run"], env=env, text=True
            )
            self.assertIn("Install driver package libva-mesa-driver", preview)
            drivers.write_text("driver linux-lts\n")
            result = subprocess.run(
                [*command, "--drivers", drivers, "--force", "--dry-run"],
                env=env,
                text=True,
                capture_output=True,
            )
            self.assertEqual(result.returncode, 2)
            self.assertIn("linux-lts is managed by the host OS", result.stderr)

    def test_reload_retries_verified_search_conflict_before_other_packages(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            manifest = root / "packages.conf"
            manifest.write_text("foreign dux-search-bin\nforeign dux-calendar-bin\n")
            tools = {
                "pacman": """case "$*" in
    -Qq) printf '%s\n' base-devel flatpak git mesa vulkan-intel vulkan-radeon ;;
    '-Q -- dsearch-bin'|'-Qq -- dsearch-bin')
        [ ! -f "$MOCK_ROOT/removed" ] && echo 'dsearch-bin 2.0.0-1' ;;
    '-Qq -- '*) exit 0 ;;
    *) exit 99 ;;
esac""",
                "sudo": """case "$*" in
    '-v'|'pacman -Syu --needed --noconfirm --') ;;
    'pacman -R --noconfirm -- dsearch-bin')
        echo remove >> "$MOCK_ROOT/commands"
        touch "$MOCK_ROOT/removed" ;;
    *) exit 99 ;;
esac""",
                "flatpak": '[ "$1" = list ]',
                "yay": """for package do :; done
echo "$package" >> "$MOCK_ROOT/commands"
if [ "$package" = dux-search-bin ] && [ ! -f "$MOCK_ROOT/removed" ]; then
    echo ':: dux-search-bin-2.2.1-1 and dsearch-bin-2.0.0-1 are in conflict (dsearch). Remove dsearch-bin? [y/N] error: unresolvable package conflicts detected'
    echo ':: dux-search-bin-2.2.1-1 and dsearch-bin-2.0.0-1 are in conflict'
    exit 1
fi""",
            }
            for name, body in tools.items():
                executable = root / name
                executable.write_text(f"#!/bin/sh\n{body}\n")
                executable.chmod(0o755)
            env = dict(os.environ, PATH=f"{root}:{os.environ['PATH']}",
                       HOME=directory, XDG_CONFIG_HOME=directory, MOCK_ROOT=directory)
            result = subprocess.run(
                [REPO / "reload.sh", "--device", "auto", "--config", manifest],
                env=env, text=True, capture_output=True,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual(
                (root / "commands").read_text().splitlines(),
                ["dux-search-bin", "remove", "dux-search-bin", "dux-calendar-bin"],
            )
            self.assertIn("Resolved package conflicts for dux-search-bin", result.stdout)

    def test_yay_prerequisite_prefers_repository_and_skips_existing_binary(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            tools = {
                "pacman": 'test "$*" = "-Si -- yay" && test "$YAY_REPOSITORY" = yes',
                "sudo": """
test "$*" = "pacman -S --needed --noconfirm -- yay" || exit 99
printf '#!/bin/sh\nexit 0\n' > "$MOCK_ROOT/yay"
/usr/bin/chmod +x "$MOCK_ROOT/yay"
echo installed
""",
            }
            for name, body in tools.items():
                executable = root / name
                executable.write_text(f"#!/bin/sh\n{body}\n")
                executable.chmod(0o755)

            env = dict(os.environ, PATH=directory, MOCK_ROOT=directory, YAY_REPOSITORY="yes")
            command = [
                "/usr/bin/bash", "-c", 'source "$1"; ensure_yay "$2"', "bash",
                REPO / "scripts/ensure-yay.sh",
            ]
            self.assertIn(
                "from the configured repositories",
                subprocess.check_output([*command, "true"], env=env, text=True),
            )
            self.assertIn(
                "from the AUR",
                subprocess.check_output(
                    [*command, "true"], env=dict(env, YAY_REPOSITORY="no"), text=True
                ),
            )
            self.assertFalse((root / "yay").exists())
            self.assertEqual(
                subprocess.check_output([*command, "false"], env=env, text=True).strip(),
                "installed",
            )
            self.assertEqual(
                subprocess.check_output([*command, "false"], env=env, text=True), ""
            )

    def test_graphics_detection_handles_hybrid_systems_and_ignores_non_gpus(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for number, (vendor, device_class) in enumerate(
                [("0x8086", "0x030000"), ("0x1002", "0x030200"), ("0x10de", "0x020000")]
            ):
                device = root / str(number)
                device.mkdir()
                (device / "vendor").write_text(vendor + "\n")
                (device / "class").write_text(device_class + "\n")
            rows = subprocess.check_output(
                [
                    "bash", "-c", 'source "$1"; detect_graphics_packages "$2"', "bash",
                    REPO / "scripts/hardware-profile.sh", root,
                ],
                text=True,
            )
            self.assertEqual(
                rows.splitlines(), ["driver mesa", "driver vulkan-intel", "driver vulkan-radeon"]
            )


if __name__ == "__main__":
    unittest.main()
