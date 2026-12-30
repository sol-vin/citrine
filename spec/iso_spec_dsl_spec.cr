require "./spec_helper"
require "../src/citrine/spec/iso_spec"

describe "Citrine ISO Testing DSL (PCSX2 Engine Supervisor)" do
  before_all do
    sample_iso = "examples/basic/01_the_program/game.iso"
    tc = Citrine::Spec::Ps2TestCase.new("01_the_program_iso_build")
    tc.target("examples/basic/01_the_program/main.cr")
    bytes, _sm = tc.compile
    Citrine::IsoBuilder.build(sample_iso, bytes, boot_screen: false)
  end

  it "loads existing ISO and executes boot verification" do
    test_case = Citrine::Spec::IsoTestCase.new("01_the_program_iso")
    test_case.load("examples/basic/01_the_program/game.iso")
    test_case.iso_path.should eq("examples/basic/01_the_program/game.iso")

    result = test_case.boot_pcsx2(timeout: 5.seconds)
    result.should_boot_cleanly
    result.should_preserve_spram
    result.should_not_exceed_boot_time(15.0.seconds)
  end

  it "asserts failure when boot time exceeds threshold" do
    res = Citrine::Spec::Ps2ExecutionResult.new(
      lines: ["Boot completed"],
      boot_time_seconds: 4.5
    )

    expect_raises(Spec::AssertionFailed, /Expected boot time to not exceed 2.0s/) do
      res.should_not_exceed_boot_time(2.0.seconds)
    end
  end

  it "discovers built example ISOs using test_all_isos" do
    discovered_count = 0
    Citrine::Spec.test_all_isos("examples/basic/01_the_program/game.iso", timeout: 4.seconds) do |iso_path, result|
      File.exists?(iso_path).should be_true
      result.should_boot_cleanly
      result.should_preserve_spram
      discovered_count += 1
    end

    discovered_count.should be >= 1
  end
end
