"""Run synthetic vehicle, charging and weather tests without an iPhone or network."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]


def models(name, start, end):
    code = (root / (name + ".swift")).read_text()
    a = code.index(start)
    return code[a:code.index(end, a)]


with tempfile.TemporaryDirectory() as tmp:
    def run(name, files, support=""):
        swift = Path(tmp) / "Inputs.swift"
        swift.write_text("import Foundation\n" + support + "\n" + (root / "Tests" / (name + ".swift")).read_text())
        binary = Path(tmp) / name
        cmd = ["xcrun", "swiftc", "-DTELEMETRY_TESTS", "-warnings-as-errors", swift,
               *(f + ".swift" for f in files), "-o", binary]
        subprocess.run(cmd, check=True, cwd=root)
        subprocess.run([binary], check=True, cwd=root)

    core = ["Readings", "OwnerFeed"]
    map_models = ["StationMath", "NearbySearch", "StationPlan"]
    run("StationChecks", map_models)
    run("ChargeChecks", core + map_models + ["ChargingHistory", "ChargeEstimate"],
        models("CostPane", "struct LedgerItem:", "    fileprivate static let categories") + "}\n" +
        models("RoutePane", "struct RouteEstimate {", "private struct RouteColors"))
    run("CommuteChecks", core + ["Journey", "EnergyModel", "DrivingScenes", "CommuteModel"],
        models("OwnerControl", "struct OwnerClimate:", "enum OwnerIssue:"))

    run("OwnerSafety", core + ["PhoneFeed", "DuoSignals"],
        models("OwnerControl", "enum OwnerAction:", "struct OwnerControlSheet:") +
        models("ControlPanel", "enum CabinSeat:", "struct ShortcutRun") +
        models("ControlPanel", "struct HomeActions {", "private extension CarAction") +
        models("ControlPanel", "private struct ControlRequest {", "private struct ControlPrompt:") +
        models("ControlPanel", "private extension CarAction {\n    var needsHomeShortcut:", "private struct HomePress:"))
