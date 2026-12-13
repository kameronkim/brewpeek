import Foundation
import XCTest
@testable import BrewPeek

final class DependencyLogTests: XCTestCase {
  func testSupportedHeadingFormatsPreserveParentsAndCanonicalNames() throws {
    for (line,parent,names) in DependencyHeadings.cases {
      let parsed = try XCTUnwrap(HomebrewDependencyHeading.parse(line),line)
      XCTAssertEqual(parsed.parent,parent,line); XCTAssertEqual(parsed.names,names,line)
    }
  }

  func testMalformedAndUnrelatedLinesDoNotCreateDependencies() {
    for line in ["==> Upgrading ffmpeg","Downloading sdl3","Warning: Installing ffmpeg dependency: sdl3","Installing ffmpeg dependency: sdl3;rm","Installing ffmpeg dependency: ../sdl3","Installing ffmpeg dependency: sdl3 extra-text","Installing bad parent dependency: sdl3","Installing dependencies for ffmpeg:","Installing ffmpeg dependency: sdl3 (unterminated"] {
      XCTAssertNil(HomebrewDependencyHeading.parse(line),line)
    }
  }

  func testDependencySummaryPublishesEachNewDependencyUnderItsTappedParent() throws {
    let fixture = try DependencyLogFixture()
    let parent = "vendor/media/ffmpeg"
    let names = ["sdl3", "vendor/lang/python@3.14"]
    let after = fixture.before + names.map { DependencyLogFixture.formula($0, "2") }
    let (events, _) = try fixture.run(
      ["Installing dependencies for vendor/media/ffmpeg: sdl3 and vendor/lang/python@3.14"],
      parent: parent, after: after)
    let items = DependencyLogFixture.activityPackages(events)
    for name in names {
      let item = try XCTUnwrap(items.first { $0["id"] as? String == "formula:" + name })
      XCTAssertEqual(item["relationship"] as? String, "Required by " + parent)
    }
  }

  func testQualifiedActivityNeverMatchesAnotherTapEvenWithOnlyOneRow() {
    var matcher = PackageActivityMatcher()
    for identity in [HomebrewPackageName.formula("demo"), .formula("vendor/tools/demo")] {
      XCTAssertFalse(matcher.matches(identity, in: "Upgrading other/tools/demo", allowBare: true))
      XCTAssertFalse(matcher.matches(identity, in: "Downloading demo/tools/other", allowBare: true))
      XCTAssertTrue(matcher.matches(identity, in: "Upgrading " + identity.qualifiedName, allowBare: false))
      XCTAssertTrue(matcher.matches(identity, in: "Downloading demo", allowBare: true))
      XCTAssertFalse(matcher.matches(identity, in: "Downloading demo", allowBare: false))
    }
  }

  func testSameNameTapAndCaskProgressIsNotGuessedFromBareNames() throws {
    let f = try DependencyLogFixture()
    let (collision,_) = try f.run(["Installing ffmpeg dependency: sdl3 (2.0)"],after:f.before+[DependencyLogFixture.formula("sdl3","2")],includeAll:true)
    let states = collision.compactMap { $0["states"] as? [String:String] }.last ?? [:]
    XCTAssertEqual(states["formula:vendor/libs/sdl3"],"Waiting for Homebrew")
    XCTAssertEqual(states["cask:ffmpeg"],"Waiting for Homebrew")
    let (qualified,_) = try f.run(["Installing vendor/media/ffmpeg dependency: vendor/libs/sdl3 (1 -> 2)"],after:f.before,includeAll:true)
    XCTAssertEqual(qualified.compactMap { $0["states"] as? [String:String] }.last?["formula:ffmpeg"],"Waiting for Homebrew")
    let (ambiguous,_) = try f.run(["Downloading ffmpeg"],after:f.before,includeAll:true)
    XCTAssertFalse(ambiguous.compactMap { $0["states"] as? [String:String] }.contains { $0["cask:ffmpeg"] == "Downloading…" })
  }

  func testRepeatedHeadingsDoNotDuplicateDependenciesOrAttachWrongParent() throws {
    let f = try DependencyLogFixture()
    let repeated = ["Installing dependencies for vendor/media/ffmpeg: vendor/libs/sdl3 and python@3.14","Upgrading vendor/media/ffmpeg dependency: vendor/libs/sdl3 (1 -> 2)","Installing vendor/media/ffmpeg dependency: python@3.14 (3.14.8)"]
    let (events,_) = try f.run(repeated,parent:"vendor/media/ffmpeg",after:f.before,includeAll:true)
    let items = DependencyLogFixture.activityPackages(events)
    XCTAssertEqual(items.filter { $0["id"] as? String == "formula:vendor/libs/sdl3" }.count,1)
    XCTAssertEqual(items.first { $0["id"] as? String == "formula:python@3.14" }?["relationship"] as? String,"Required by vendor/media/ffmpeg")
    let (sameName,_) = try f.run(["Installing ffmpeg dependency: cask-safe (1.0)"],after:f.before,includeAll:true)
    XCTAssertEqual(DependencyLogFixture.activityPackages(sameName).first { $0["name"] as? String == "cask-safe" }?["relationship"] as? String,"Required by ffmpeg (formula)")
    XCTAssertTrue(try HomebrewPackages(brew:f.brew).installed().contains { $0.id == "cask:ffmpeg" })
    let (unknownParent,_) = try f.run(["Installing vendor/media/ffmpeg dependency: newdep (1.0)"],parent:"ffmpeg",after:f.before)
    XCTAssertEqual(DependencyLogFixture.activityPackages(unknownParent).first { $0["name"] as? String == "newdep" }?["relationship"] as? String,"")
  }

  func testMissingDependencyCannotBorrowAnotherTapsInstalledVersion() throws {
    let fixture = try DependencyLogFixture()
    let (_, result) = try fixture.run(
      ["Installing ffmpeg dependency: alpha/tools/sdl3 (2.0)"], after: fixture.before, status: "1")
    let rows = try XCTUnwrap(result["packages"] as? [Record])
    let missing = try XCTUnwrap(rows.first { $0["id"] as? String == "formula:alpha/tools/sdl3" })
    XCTAssertEqual(missing["actualVersion"] as? String, "Not installed")
    XCTAssertEqual(missing["outcome"] as? String, "failed")
    XCTAssertFalse(rows.contains { $0["id"] as? String == "formula:vendor/libs/sdl3" })
  }

  func testSuccessLookingLogsAndVersionAnnotationsCannotOverrideMetadata() throws {
    let f = try DependencyLogFixture()
    for exit in ["0","1"] {
      let (_,result) = try f.run(["Installing ffmpeg dependency: ghost (9.0)","🍺 ghost installed successfully"],after:f.before,status:exit)
      let ghost = try XCTUnwrap((result["packages"] as? [Record])?.first { $0["name"] as? String == "ghost" })
      XCTAssertFalse(["installed","updated"].contains(ghost["outcome"] as? String ?? ""))
      XCTAssertEqual(ghost["actualVersion"] as? String,"Not installed")
    }
    let (_,positive) = try f.run(["Installing ffmpeg dependency: sdl3 (9.9.9)"],after:f.before+[DependencyLogFixture.formula("sdl3","2")])
    let item = try XCTUnwrap((positive["packages"] as? [Record])?.first { $0["name"] as? String == "sdl3" })
    XCTAssertEqual(item["outcome"] as? String,"installed"); XCTAssertEqual(item["actualVersion"] as? String,"2")
  }
}
