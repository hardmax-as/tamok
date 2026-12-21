#!/usr/bin/env python3
"""Unit tests for scripts/xcresult-failures."""

from __future__ import annotations

import importlib.machinery
import importlib.util
import subprocess
import unittest
from pathlib import Path

SCRIPT_PATH = Path(__file__).resolve().parent.parent / "xcresult-failures"


def load_script():
    loader = importlib.machinery.SourceFileLoader("xcresult_failures", str(SCRIPT_PATH))
    spec = importlib.util.spec_from_loader("xcresult_failures", loader)
    assert spec is not None
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


SCRIPT = load_script()


def message(text, line=12):
    return {
        "nodeType": "Failure Message", "name": text,
        "sourceLocation": {"filePath": "/work/apps/ios/InboxUITests.swift", "lineNumber": line},
    }


def case(name, result="Failed", children=(), **extra):
    return {"nodeType": "Test Case", "nodeIdentifier": name, "result": result, "children": list(children), **extra}


def results(*cases):
    suite = {"nodeType": "Test Suite", "result": "Failed", "children": list(cases)}
    return {"testNodes": [{"nodeType": "Test Plan", "children": [{"nodeType": "UI test bundle", "children": [suite]}]}]}


class XcresultFailuresTests(unittest.TestCase):
    def test_lists_only_failed_tests_with_file_line_and_message(self) -> None:
        lines = SCRIPT.report(results(
            case("A/testPasses()", "Passed"),
            case("A/testSkipped()", "Skipped", [message("not run")]),
            case("A/testFails()", children=[message("XCTAssertTrue failed - the row opens")], duration="45\u202fs"),
        ))
        self.assertEqual(lines, [
            "== 1 failed test",
            "  A/testFails() (45 s)",
            "    InboxUITests.swift:12: XCTAssertTrue failed - the row opens",
        ])

    def test_finds_messages_under_arguments_and_repetitions(self) -> None:
        arguments = {"nodeType": "Arguments", "name": "size: large", "children": [message("too small", 7)]}
        lines = SCRIPT.report(results(case("B/sizes(size:)", children=[arguments])))
        self.assertIn("    InboxUITests.swift:7: too small", lines)

    def test_limits_messages_their_length_and_the_number_of_tests(self) -> None:
        many = [message(f"m{i}") for i in range(SCRIPT.MAX_MESSAGES + 3)]
        lines = SCRIPT.report(results(case("C/testMany()", children=many)))
        self.assertEqual(len(lines), 2 + SCRIPT.MAX_MESSAGES + 1)
        self.assertEqual(lines[-1], "    and 3 more")
        long = SCRIPT.report(results(case("C/testLong()", children=[message("x" * 5000)])))
        self.assertLessEqual(len(long[-1]), SCRIPT.MAX_LENGTH + 4)
        tests = SCRIPT.report(results(*[case(f"C/test{i}()") for i in range(SCRIPT.MAX_TESTS + 2)]))
        self.assertEqual(tests[-1], "  and 2 more failed tests")

    def test_a_message_stays_on_one_line_without_control_characters(self) -> None:
        lines = SCRIPT.report(results(case("D/testLines()", children=[message("one\n::error::two\x1b[31m three")])))
        self.assertEqual(lines[-1], "    InboxUITests.swift:12: one ::error::two [31m three")

    def test_a_failed_test_without_a_message_says_so(self) -> None:
        self.assertEqual(SCRIPT.report(results(case("E/testCrash()")))[-1], "    no failure message in the result bundle")

    def test_an_unreadable_bundle_is_reported_and_exits_zero(self) -> None:
        run = subprocess.run([str(SCRIPT_PATH), "/nonexistent.xcresult"], capture_output=True, text=True, check=False)
        self.assertEqual(run.returncode, 0)
        self.assertIn("no report from /nonexistent.xcresult", run.stdout)


if __name__ == "__main__":
    unittest.main()
