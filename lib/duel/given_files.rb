# frozen_string_literal: true

require_relative "config"

module Duel
  # The files that a run is of where it's given some (--file), instead of
  # those that its configuration names: ones of benchmarks, which its
  # workers load, and scripts, which define none, and so are each measured
  # whole, as a process benchmark (see DSL#duel_process).
  # @api private
  module GivenFiles
    # What a file that defines something for Duel to run calls: duel, or
    # another DSL method of its own or a plugin's (duel_process, or
    # duel-rank's duel_rank).
    DEFINES = /\A(?:duel(?:_\w+)?|⚔️?)\z/

    # A line with a call of one, as text, for where Prism won't load (see
    # Config.prism?). A comment isn't one.
    LINE = /\A[^#]*(?<![\p{Word}.@$:\/"'-])(?:self\.)?(?:duel(?:_\p{Word}+)?|⚔️?)(?![\p{Word}?!\/-])/

    # How a worker is told of each (see .environment).
    FILE = "file:"
    SCRIPT = "script:"

    # What tells a worker of a run of +mode+'s (see Duel.mode) to load
    # +files+, by their paths, and no others, and those of them that are
    # scripts. A file that +config+ names too is one of benchmarks, however
    # it defines them. Only `duel`'s kind of run measures a script: another
    # has nothing to run in one, which is an Error.
    def self.environment(files, config, mode)
      scripts = files - config.matching(config.files(mode))
      scripts = scripts.reject { |path| defines?(path) }
      unless mode == :duel || scripts.empty?
        raise Error, "#{short(scripts.fetch(0), config.root)} defines nothing for #{DSL.run_of(mode)} to run (--file)"
      end

      {FILES => files.map { |path| "#{scripts.include?(path) ? SCRIPT : FILE}#{path}" }.join("\n")}
    end

    # The scripts that +environment+ (see .environment) names.
    def self.scripts(environment) = named(environment, SCRIPT)

    # The files that a worker loads: those that +environment+ names, once
    # its scripts are defined as benchmarks, or else +config+'s.
    def self.load(config, environment = ENV)
      return config.files_of(Duel.mode) unless environment.key?(FILES)

      scripts(environment).each do |path|
        name = name_of(path, config.root)
        process = {"command" => nil, "code" => nil, "runs" => nil, "script" => path} #: Definition::process
        Duel.benchmarks[name] = Definition.new(name, PROCESS_JUDGE, path, nil, {}, process)
      end
      named(environment, FILE)
    end

    # What the script at +path+ is called: its path (see .short), and that
    # it's measured whole, for every report to say so.
    def self.name_of(path, root) = "#{short(path, root)} (whole process)"

    # +path+, from +root+ where it's in it.
    def self.short(path, root) = path.delete_prefix(File.join(root, ""))

    # Whether the file at +path+ calls a method that defines something for
    # Duel to run (see DEFINES), on no receiver but self.
    def self.defines?(path)
      return defined_in?(Prism.parse_file(path).value) if Config.prism?

      File.foreach(path, encoding: Encoding::UTF_8).any? { |line| line.scrub.match?(LINE) }
    end

    # Whether +node+, a Prism node, or one in it, is such a call.
    def self.defined_in?(node)
      return true if node.type == :call_node && [nil, :self_node].include?(node.receiver&.type) && node.name.match?(DEFINES)

      node.compact_child_nodes.any? { |child| defined_in?(child) }
    end

    # The paths that +environment+ names as +kind+ (FILE or SCRIPT).
    def self.named(environment, kind)
      environment.fetch(FILES).lines(chomp: true).filter_map { |line| line.delete_prefix(kind) if line.start_with?(kind) }
    end
    private_class_method :named, :defined_in?
  end
end
