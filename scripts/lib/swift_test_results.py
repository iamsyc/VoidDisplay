"""Read the xUnit siblings emitted by one SwiftPM run."""
import json
from pathlib import Path
import sys
from xml.etree import ElementTree


def read_cases(directory):
    results = []
    for file in sorted(Path(directory).glob("*.xml")):
        xml = file.read_text(encoding="utf-8")
        if "<!DOCTYPE" in xml:
            raise ValueError(f"DOCTYPE in {file.name}")
        root = ElementTree.fromstring(xml)
        if root.tag not in {"testsuites", "testsuite"}:
            raise ValueError(f"Invalid suite root in {file.name}")
        for suite in ([root] if root.tag == "testsuite" else root):
            if suite.tag != "testsuite":
                raise ValueError(f"Unexpected {suite.tag} in {file.name}")
            # Swift Testing records skipped methods separately from the test count.
            tests = int(suite.attrib["tests"])
            skipped = int(suite.get("skipped", 0))
            cases = suite.findall("testcase")
            if tests < 0 or skipped < 0 or tests + skipped != len(cases):
                raise ValueError(f"Inconsistent suite count in {file.name}")
            for child in suite:
                if child.tag in {"testsuite", "error", "failure"}:
                    raise ValueError(f"Unexpected {child.tag} in {file.name}")
            for case in cases:
                name, method = case.get("classname"), case.get("name")
                if not name or not method or case.find("testcase") is not None:
                    raise ValueError(f"Invalid test identity in {file.name}")
                status = "passed"
                if case.find("failure") is not None or case.find("error") is not None:
                    status = "failed"
                elif case.find("skipped") is not None:
                    status = "skipped"
                results.append({"id": f"{name}/{method}", "status": status})
    if not results:
        raise ValueError("No Swift tests")
    return results


if __name__ == "__main__":
    try:
        json.dump(read_cases(sys.argv[1]), sys.stdout, separators=(",", ":"))
    except (OSError, ValueError, KeyError, ElementTree.ParseError) as error:
        sys.exit(f"Missing or invalid xUnit output: {error}")
