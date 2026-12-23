import hashlib
import os
import runpy
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
from unittest.mock import patch

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "name-ratchet.py")
CHECK = runpy.run_path(SCRIPT)["main"]
FIXTURE_DIGEST = hashlib.sha256(b"demo").digest()
SOURCES = os.path.join("apps", "tandem-mac", "Sources", "Tandem")
SECOND = os.path.join("prototypes", "assistant-ui", "Sources", "TandemAssistantUI")


class NameRatchetTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = self.temp.name
        os.makedirs(os.path.join(self.root, SOURCES))
        os.makedirs(os.path.join(self.root, SECOND))
        os.makedirs(os.path.join(self.root, "scripts"))
        self.baseline = os.path.join(self.root, "scripts", "baseline.txt")

    def tearDown(self):
        self.temp.cleanup()

    def write(self, name, lines, folder=SOURCES):
        with open(os.path.join(self.root, folder, name), "w") as handle:
            handle.write("\n".join(lines) + "\n")

    def baseline_text(self):
        with open(self.baseline) as handle:
            return handle.read()

    def counts(self, lines):
        self.write("T.swift", lines)
        self.run_script("--update")
        text = self.baseline_text().strip()
        return int(text.split()[0]) if text else 0

    def run_script(self, *extra):
        args = [SCRIPT, "--root", self.root, "--baseline", self.baseline, *extra]
        output = StringIO()
        with patch.object(sys, "argv", args), patch("pi_assistant.PREVIOUS_NAME_DIGEST", FIXTURE_DIGEST), redirect_stdout(output):
            status = CHECK()
        return subprocess.CompletedProcess(args, status, stdout=output.getvalue())

    def test_previous_settings_follow_links_and_protect_missing_children(self):
        from pi_assistant import protected_settings

        home = Path(self.root).resolve()
        current = home / ".tandem"
        previous = home / ".demo"
        other = home / ".work"
        with patch.object(Path, "home", return_value=home), patch("pi_assistant.PREVIOUS_NAME_DIGEST", FIXTURE_DIGEST):
            self.assertEqual(protected_settings(previous / "scratch"), [current, previous])
            self.assertEqual(protected_settings(other), [current])
            saved = home / "saved"
            saved.mkdir()
            previous.symlink_to(saved, target_is_directory=True)
            self.assertEqual(protected_settings(saved / "child"), [current, saved])
            with patch.object(Path, "iterdir", side_effect=PermissionError):
                with self.assertRaises(PermissionError):
                    protected_settings(saved / "child")
                self.assertEqual(protected_settings(previous), [current, saved])

    def test_previous_location_names_are_not_exempt(self):
        self.write("AppLocations.swift", ['static let name = "Demo"'])
        open(self.baseline, "w").close()
        self.assertEqual(self.run_script().returncode, 1)

    def test_new_literal_in_a_saved_data_file_still_fails(self):
        self.write("AppLocations.swift", ['let a = "Demo"', 'let b = "Demo"'])
        open(self.baseline, "w").close()
        result = self.run_script()
        self.assertEqual(result.returncode, 1)
        self.assertIn("AppLocations.swift", result.stdout)

    def test_changed_saved_data_literal_with_the_same_first_line_fails(self):
        self.write("AppLocations.swift", ['let a = "Demo\\nNew text"'])
        open(self.baseline, "w").close()
        self.assertEqual(self.run_script().returncode, 1)

    def test_saved_data_text_elsewhere_still_fails(self):
        self.write("Other.swift", ['let a = "Demo"'])
        open(self.baseline, "w").close()
        self.assertEqual(self.run_script().returncode, 1)

    def test_added_literal_fails_with_file_and_line(self):
        self.write("A.swift", ['let a = "Demo one"'])
        self.assertEqual(self.run_script("--update").returncode, 0)
        self.assertEqual(self.run_script().returncode, 0)
        self.write("A.swift", ['let a = "Demo one"', "let b = 1", 'let c = "Demo two"'])
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("A.swift:3", result.stdout)

    def test_new_file_with_a_literal_fails(self):
        self.write("A.swift", ["let a = 1"])
        self.assertEqual(self.run_script("--update").returncode, 0)
        self.write("B.swift", ['let b = "Ask Demo"'])
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("B.swift:1", result.stdout)

    def test_removed_literal_asks_for_update_then_passes(self):
        self.write("A.swift", ['let a = "Demo one"', 'let c = "Demo two"'])
        self.assertEqual(self.run_script("--update").returncode, 0)
        self.write("A.swift", ['let a = "Demo one"'])
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("--update", result.stdout)
        self.assertEqual(self.run_script("--update").returncode, 0)
        self.assertEqual(self.run_script().returncode, 0)

    def test_update_refuses_an_increase(self):
        self.write("A.swift", ['let a = "Demo one"'])
        self.assertEqual(self.run_script("--update").returncode, 0)
        self.write("A.swift", ['let a = "Demo one"', 'let c = "Demo two"'])
        before = self.baseline_text()
        result = self.run_script("--update")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.baseline_text(), before)

    def test_multiline_string_counts_once_at_its_first_line(self):
        self.write("A.swift", ["let a = 1", 'let b = """', "  hello", "  Demo is here", '  """'])
        self.assertEqual(self.run_script("--update").returncode, 0)
        self.assertEqual(self.baseline_text().split()[0], "1")
        self.write("A.swift", ["let a = 1", 'let b = """', "  hello", "  Demo is here", '  """', 'let c = """', "  Demo", '  """'])
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("A.swift:6", result.stdout)

    def test_multiline_string_with_a_continuation(self):
        self.assertEqual(self.counts(['let b = """', "  Ask \\", "  Demo now", '  """']), 1)

    def test_concatenated_literals(self):
        self.assertEqual(self.counts(['let a = "Ask " + "De" + "mo today"', 'let b = "D" +', '    #"em"# + "o"']), 2)

    def test_a_later_fragment_cannot_hide_an_existing_literal(self):
        self.assertEqual(self.counts(['let a = "Demo" + "House"']), 1)

    def test_distinct_literals_are_not_concatenated(self):
        self.assertEqual(self.counts(['let a = ["De", "mo"]', 'let b = "De" + user + "mo"']), 0)

    def test_raw_strings(self):
        self.assertEqual(self.counts(['let a = #"Ask "Demo" now"#', 'let b = ##"x "# Demo"##']), 2)

    def test_raw_multiline_string(self):
        self.assertEqual(self.counts(['let a = #"""', '  say "Demo" """ again', '  """#']), 1)

    def test_literal_nested_in_an_interpolation(self):
        self.assertEqual(self.counts(['let a = "Hello \\(name ?? "Demo")"']), 1)

    def test_nested_interpolation_in_a_raw_string(self):
        self.assertEqual(self.counts(['let a = #"Hi \\#(who ?? "Demo") there"#']), 1)

    def test_outer_literal_without_the_word_is_not_counted_for_interpolated_code(self):
        self.assertEqual(self.counts(['let a = "Hello \\(Demo.name)"']), 0)

    def test_comments_are_skipped_including_nested_blocks(self):
        lines = ["/* outer /* inner \"Demo\" */ still \"Demo\" comment */", 'let a = "fine"', '// "Demo" in a line comment']
        self.assertEqual(self.counts(lines), 0)

    def test_escaped_quote_before_the_word(self):
        self.assertEqual(self.counts(['let a = "say \\"Demo\\" now"']), 1)

    def test_comment_markers_inside_strings_are_not_comments(self):
        self.assertEqual(self.counts(['let a = "http://x /* Demo */"']), 1)

    def test_literal_added_in_a_second_root_fails(self):
        self.write("A.swift", ["let a = 1"])
        self.write("B.swift", ["let b = 1"], SECOND)
        self.assertEqual(self.run_script("--update").returncode, 0)
        self.write("B.swift", ['let b = "Demo"'], SECOND)
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("TandemAssistantUI/B.swift:1", result.stdout)

    def test_unscanned_local_package_fails(self):
        manifest = os.path.join(self.root, "apps", "tandem-mac", "Package.swift")
        with open(manifest, "w") as handle:
            handle.write('dependencies: [.package(path: "../../prototypes/assistant-ui"), .package(path: "../../prototypes/other")]\n')
        self.write("A.swift", ["let a = 1"])
        result = self.run_script("--update")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("prototypes/other", result.stdout)

    def test_covered_local_package_passes(self):
        manifest = os.path.join(self.root, "apps", "tandem-mac", "Package.swift")
        with open(manifest, "w") as handle:
            handle.write('dependencies: [.package(path: "../../prototypes/assistant-ui")]\n')
        self.write("A.swift", ["let a = 1"])
        self.assertEqual(self.run_script("--update").returncode, 0)

    def test_extended_regex_literal_hides_a_quote(self):
        self.assertEqual(self.counts(['let regex = #/"/#; let label = "Demo"']), 1)

    def test_extended_regex_literal_body_is_not_a_string(self):
        self.assertEqual(self.counts(['let regex = #/"Demo"/#']), 0)

    def test_multiline_extended_regex_literal(self):
        self.assertEqual(self.counts(["let regex = ##/", '  "Demo" /# still', "/##", 'let label = "Demo"']), 1)

    def manifest(self, line):
        path = os.path.join(self.root, "apps", "tandem-mac", "Package.swift")
        with open(path, "w") as handle:
            handle.write("dependencies: [\n" + line + "\n]\n")
        self.write("A.swift", ["let a = 1"])

    def test_raw_string_package_path_is_checked(self):
        self.manifest('.package(path: #"../../prototypes/other"#),')
        result = self.run_script("--update")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("prototypes/other", result.stdout)

    def test_package_path_after_another_argument_is_checked(self):
        self.manifest('.package(name: "Other", path: "../../prototypes/other"),')
        result = self.run_script("--update")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("prototypes/other", result.stdout)

    def test_unreadable_package_path_fails_with_its_line(self):
        self.manifest(".package(path: otherPath),")
        result = self.run_script("--update")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Package.swift:2", result.stdout)

    def test_covered_package_and_remote_package_pass(self):
        self.manifest('.package(url: "https://example.com/path: x.git", from: "1.0.0"),\n.package(name: "UI", path: "../../prototypes/assistant-ui"),')
        self.assertEqual(self.run_script("--update").returncode, 0)

    def assert_new_literal_fails(self, literal):
        self.write("A.swift", ["let a = 1"])
        self.assertEqual(self.run_script("--update").returncode, 0)
        self.write("A.swift", ["let a = 1", "let b = " + literal])
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("A.swift:2", result.stdout)
        before = self.baseline_text()
        self.assertNotEqual(self.run_script("--update").returncode, 0)
        self.assertEqual(self.baseline_text(), before)

    def test_escaped_whitespace_before_the_word(self):
        self.assert_new_literal_fails(r'"Hello\nDemo"')

    def test_escaped_whitespace_after_the_word(self):
        self.assert_new_literal_fails(r'"Demo\nReady"')

    def test_escaped_tab_around_the_word(self):
        self.assert_new_literal_fails(r'"Hello\tDemo\tnow"')

    def test_escaped_whitespace_in_a_raw_string(self):
        self.assert_new_literal_fails(r'#"Hello\#nDemo"#')

    def test_unicode_escape_before_the_word(self):
        self.assert_new_literal_fails(r'"Hello\u{0020}Demo"')

    def test_unknown_escape_never_glues_words(self):
        self.assert_new_literal_fails(r'"Hello\qDemo"')

    def test_other_words_do_not_count(self):
        self.write("A.swift", ['let a = "DemoHouse"', 'let b = Demo', 'let c = "demo"'])
        self.assertEqual(self.run_script("--update").returncode, 0)
        self.assertEqual(self.baseline_text(), "")

    def test_escaped_newline_does_not_shift_later_lines(self):
        self.write("A.swift", ['let a = "one\\ntwo"', "let b = 1", 'let c = "Demo"'])
        result = self.run_script()
        self.assertIn("A.swift:3:", result.stdout)

    def test_several_escaped_newlines_do_not_shift_later_lines(self):
        self.write("A.swift", ['let a = "a\\nb\\nc\\r\\n"', 'let b = "\\u{0A}\\u{000A}"', 'let c = "Demo"'])
        result = self.run_script()
        self.assertIn("A.swift:3:", result.stdout)
        self.assertNotIn("A.swift:4:", result.stdout)

    def test_raw_string_escaped_newline_does_not_shift_later_lines(self):
        self.write("A.swift", ['let a = #"x\\#ny"#', 'let b = "Demo"'])
        result = self.run_script()
        self.assertIn("A.swift:2:", result.stdout)

    def test_multiline_literal_reports_start_and_later_lines(self):
        self.write(
            "A.swift",
            ['let a = """', "first\\nsecond", "Demo", '"""', "let b = 1", 'let c = "Demo"'],
        )
        result = self.run_script()
        self.assertIn("A.swift:1:", result.stdout)
        self.assertIn("A.swift:6:", result.stdout)

    def test_line_continuation_inside_literal_counts_source_newline(self):
        self.write("A.swift", ['let a = "one \\', 'two"', 'let b = "Demo"'])
        result = self.run_script()
        self.assertIn("A.swift:3:", result.stdout)


if __name__ == "__main__":
    unittest.main()
