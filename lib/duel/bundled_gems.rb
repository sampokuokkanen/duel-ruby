# frozen_string_literal: true

require_relative "../duel"

module Duel
  # The runner's bundle, for a Ruby that can't run Bundler (a runtime's
  # bundle: :pure_ruby, see Runtime#initialize): the runner, under
  # Bundler, has found each gem already, so the directories of those that
  # are all Ruby go on the workers' load path, with -I. A gem with a native
  # extension is left out, as its build is for the runner's Ruby.
  # @api private
  module BundledGems
    # The directories to load of +specs+, the gems the runner loaded, that
    # are all Ruby, and the names of those left out, for the project at
    # +root+. (Neither has the project itself, whose lib/ each version
    # loads its own of, nor Duel's gems, and what they need, which every
    # worker that can gets anyway: see WorkerProcess.load_path. And one
    # that comes with Ruby isn't named, as any Ruby has its own.)
    def self.of(root, specs: Gem.loaded_specs)
      duels = specs.keys.grep(WorkerProcess::DUEL_GEM)
      needed = duels.flat_map { |name| specs.fetch(name).runtime_dependencies.map(&:name) }
      others = specs.except(*duels).each_value.reject { |spec| same?(spec.full_gem_path, root) }
      pure, native = others.partition { |spec| pure?(spec) }
      [pure.flat_map(&:full_require_paths), native.reject(&:default_gem?).map(&:name) - needed]
    end

    # Whether +spec+ is all Ruby: it builds nothing as it's installed, and
    # isn't one that was built already, for a platform.
    def self.pure?(spec) = spec.extensions.empty? && spec.platform == Gem::Platform::RUBY

    # Whether two paths are of one directory, through any link.
    def self.same?(one, other) = [one, other].map { |path| File.exist?(path) ? File.realpath(path) : path }.uniq.one?
    private_class_method :same?
  end
end
