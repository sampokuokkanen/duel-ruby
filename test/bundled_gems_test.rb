# frozen_string_literal: true

require_relative "test_helper"
require "duel/worker_process"

class BundledGemsTest < DuelTest
  cover "Duel::BundledGems*"

  # A gem's spec, as Gem.loaded_specs has it.
  def spec(name, extensions: [], platform: "ruby", dependencies: [], default: false, path: "/gems/#{name}")
    Gem::Specification.new(name, "1.0").tap do |made|
      made.extensions = extensions
      made.platform = platform
      dependencies.each { |dependency| made.add_dependency(dependency) }
      made.full_gem_path = path
      made.define_singleton_method(:full_require_paths) { ["#{path}/lib"] }
      made.define_singleton_method(:default_gem?) { default }
    end
  end

  def of(*specs, root: tmpdir) = Duel::BundledGems.of(root, specs: specs.to_h { |each| [each.name, each] })

  def test_those_that_are_all_ruby
    built = spec("json", extensions: ["ext/json/extconf.rb"])
    prebuilt = spec("nokogiri", platform: "arm64-darwin")

    assert_equal [%w[/gems/rack/lib /gems/logger/lib], %w[json nokogiri]], of(spec("rack"), built, prebuilt, spec("logger"))
    assert_equal [[], []], of
  end

  # Every worker has Duel's, and any Ruby has the gems that come with it.
  def test_those_that_go_without_saying
    duel = spec("duel", dependencies: %w[fiddle])
    plugin = spec("duel-redis", dependencies: %w[hiredis])
    native = %w[fiddle hiredis racc].map { |name| spec(name, extensions: ["extconf.rb"]) }
    theirs = spec("pathname", extensions: ["extconf.rb"], default: true)

    assert_equal [%w[/gems/duelist/lib], %w[racc]], of(duel, plugin, *native, theirs, spec("duelist"))
  end

  # Each version loads its own code, not the candidate's as a gem.
  def test_not_the_project_itself
    link = File.join(tmpdir, "link")
    project = FileUtils.mkdir_p(File.join(tmpdir, "project")).first

    assert_equal [%w[/gems/rack/lib], []], of(spec("mine", path: project), spec("rack"), root: project)
    assert_equal [[], []], of(spec("mine", path: "/gone"), root: "/gone")
    skip_links_on_jruby_on_windows
    File.symlink(project, link)

    assert_equal [%w[/gems/rack/lib], []], of(spec("mine", path: project), spec("rack"), root: link)
  end

  def test_those_the_runner_loaded
    dirs, names = Duel::BundledGems.of(tmpdir)

    assert_equal Duel::BundledGems.of(tmpdir, specs: Gem.loaded_specs), [dirs, names]
    assert(dirs.any? { |dir| dir.include?("/minitest-") })
  end
end
