# frozen_string_literal: true

require "fileutils"
require "open3"
require "rbconfig"
require "shellwords"
require_relative "../duel"
require_relative "message"
require_relative "platform"
require_relative "spawn"

module Duel
  # The Ruby each version runs on (Config#ruby): by default the runner's.
  # With :version_file, it's the one the version's own version file names
  # (.ruby-version, .tool-versions or mise.toml, in its tree or above it):
  # the runner's own, if it's that one, or else the one installed with
  # whichever of rbenv, chruby, mise and asdf has it. Or it's a path, or
  # what a block makes of the version's tree.
  # @api private
  module Rubies
    # The files that name a Ruby, in the order they're looked at in each
    # directory.
    VERSION_FILES = %w[.ruby-version .tool-versions mise.toml .mise.toml].freeze

    # What a Ruby's bin/ may name its executable: CRuby's, or else JRuby's,
    # each on Windows with .exe.
    PROGRAMS = %w[ruby ruby.exe jruby jruby.exe].freeze

    # Where chruby finds Rubies.
    CHRUBY = ["/opt/rubies", File.join(Dir.home, ".rubies")].freeze

    # Where each manager has a version of Ruby installed (its prefix), or
    # nil: rbenv's and asdf's by exact name (without "ruby-"), chruby's as
    # chruby matches it, and mise's as mise does (3.4: the newest 3.4).
    MANAGERS = {
      "rbenv" => ->(version) { Rubies.command("rbenv", "prefix", version.delete_prefix("ruby-")) },
      "chruby" => ->(version) { Rubies.chruby(version) },
      "mise" => ->(version) { Rubies.command("mise", "where", "ruby@#{version.delete_prefix("ruby-")}") },
      "asdf" => ->(version) { Rubies.command("asdf", "where", "ruby", version.delete_prefix("ruby-")) }
    }.freeze

    # A Ruby's own variables, set by a manager (chruby's gems, say) for the
    # Ruby it chose: wrong for any other.
    VARIABLES = %w[GEM_HOME GEM_PATH GEM_ROOT RUBY_ROOT RUBY_ENGINE RUBY_VERSION RUBY_PATCHLEVEL RBENV_VERSION
      MISE_RUBY_VERSION ASDF_RUBY_VERSION].freeze

    # The JVM's options for a JRuby worker. Each JVM's JIT compiles the
    # same code a little differently, as its compiling in the background
    # races its running, so one worker can be some 10% faster or slower
    # than another for its whole life. -Xbatch compiles in the
    # foreground, so what's compiled is less a matter of timing, and the
    # serial collector runs no threads of its own beside the code:
    # together they make JRuby's intervals over workers some half as
    # wide.
    JRUBY_WORKER = %w[-J-Xbatch -J-XX:+UseSerialGC].freeze

    # A JVM option that chooses its garbage collector: the JVM won't start
    # with two, so where JRUBY_OPTS chooses one, the serial one isn't
    # added.
    GARBAGE_COLLECTOR = /\A-J-XX:\+Use\w+GC\z/

    # The JVM's options for a JRuby worker that never collects (c.gc =
    # :off): the Epsilon collector, which only allocates, in place of the
    # serial one. It's experimental, so it's unlocked first: the JVM
    # won't start where it comes before the option that unlocks it.
    UNLOCK = "-J-XX:+UnlockExperimentalVMOptions"
    EPSILON = "-J-XX:+UseEpsilonGC"

    # How a JRuby worker that runs out of heap exits. Under the Epsilon
    # collector, which never frees any, that's a worker that allocated it
    # all (see WorkerProcess#read).
    OUT_OF_HEAP = 3

    # The variables that Bundler sets, or changes (see #unbundled): its
    # own, and those that Ruby and RubyGems read.
    BUNDLERS = /\A(?:BUNDLER?_\w+|RUBYOPT|RUBYLIB|GEM_HOME|GEM_PATH|MANPATH|RB_USER_INSTALL)\z/

    class << self
      # The Ruby (its executable) that +choice+ gives the version +name+d
      # ("baseline") at +root+: one that isn't there fails.
      def find(choice, root, name)
        ruby = case choice
        when nil then RbConfig.ruby
        when :version_file then from_version_file(root, name)
        when String then choice
        else choice.call(root)
        end
        raise Error, "the #{name}'s Ruby (#{ruby}) isn't there" unless File.file?(ruby) && File.executable?(ruby)

        # (Its processes start in their version's tree, and not here.)
        File.expand_path(ruby)
      end

      # The engine of +ruby+ (RUBY_ENGINE): the runner's, or what +ruby+
      # says, with +env+ and without the runner's gems (or "ruby", where it
      # can't say).
      def engine(ruby, env = {})
        engine!(ruby, env)
      rescue Failed
        "ruby"
      end

      # The same, but one that can't say fails, with what it printed.
      def engine!(ruby, env)
        return RUBY_ENGINE if runner?(ruby)

        # (Its errors read, not shown: JRuby's IO.popen on Windows ignores
        # err:, https://github.com/jruby/jruby/issues/10081.)
        out, err, status = Spawn.open3(:capture3, environment(ruby).merge(env, "RUBYOPT" => nil), ruby, "--disable-gems", "-e", "print RUBY_ENGINE")
        return out if status.success?

        raise Failed, ["#{ruby} didn't start (#{status.to_s.sub(/\Apid \d+ /, "")})", Message.text(err).chomp].reject(&:empty?).join("\n")
      rescue SystemCallError => e
        raise Failed, "#{ruby} didn't start: #{e}"
      end

      # What a worker on +engine+ starts with: +env+, and on JRuby, the
      # JVM's options in JRUBY_WORKER (+env+'s JRUBY_OPTS, or else
      # +inherited+, the runner's, before them), with the Epsilon
      # collector in place of the serial one where +gc+ (Config#gc) is
      # :off, and the option that unlocks it before every other. JRUBY_OPTS
      # that choose another collector then fail: the JVM won't start with
      # two. With no +gc+, it starts as it would without Duel.
      def worker_environment(env, engine, inherited = ENV["JRUBY_OPTS"], gc:)
        return env unless gc && engine == "jruby"

        options = env.fetch("JRUBY_OPTS") { inherited }.to_s.split
        collector = options.grep(GARBAGE_COLLECTOR)
        wanted = JRUBY_WORKER
        if gc == :off
          other = (collector - [EPSILON]).first
          raise Error, "c.gc = :off runs JRuby's workers with the Epsilon collector, and JRUBY_OPTS chooses another (#{other}): take it out" if other

          options = [UNLOCK, *(options - [UNLOCK])]
          wanted = JRUBY_WORKER.grep_v(GARBAGE_COLLECTOR) + [EPSILON]
        end
        added = wanted.reject { |option| options.include?(option) || (collector.any? && option.match?(GARBAGE_COLLECTOR)) }
        env.merge("JRUBY_OPTS" => (options + added).join(" "))
      end

      # Whether +ruby+ is the runner's own.
      def runner?(ruby) = File.realpath(ruby) == File.realpath(RbConfig.ruby)

      # The command that starts +ruby+ (whose engine is +engine+), with
      # +env+: +ruby+ itself, but on JRuby on Windows, whose jruby.exe
      # starts the JVM in a process of its own (javaw.exe), the JVM's
      # command, as `jruby -Xcommand` says it is: so the process Duel
      # measures, waits for, and kills is the one running Ruby.
      def launch(ruby, engine, env, windows: Platform::WINDOWS)
        return [ruby] unless windows && engine == "jruby"

        out, status = Spawn.open3(:capture2, env, ruby, "-Xcommand", "-e", "1")
        args = out.lines(chomp: true)
        (status.success? && args.last(2) == %w[-e 1]) ? args.first(args.size - 2) : [ruby]
      rescue SystemCallError
        [ruby]
      end

      # What a version's processes on +ruby+ get in their environment:
      # nothing on the runner's Ruby. On another, its directory first on
      # +path+ (for what they start by name, `bundle` say), and none of the
      # runner's Ruby's VARIABLES.
      def environment(ruby, path: ENV["PATH"])
        return {} if runner?(ruby)

        VARIABLES.to_h { |variable| [variable, nil] }.merge("PATH" => [File.dirname(ruby), path].compact.join(File::PATH_SEPARATOR))
      end

      # +env+, a version's processes' on +ruby+, whose PATH finds +ruby+ as
      # `ruby`: where it would find another (+ruby+ is a script that starts
      # one, say, or is named jruby), with a `ruby` first on it, made in
      # +dir+, that runs +ruby+. A process benchmark that runs `ruby` would
      # be measured on the other, and nothing would say so.
      #
      # But a script that starts its own Ruby as `ruby` would start itself
      # for ever, so it's tried first, with a `ruby` there that only notes
      # that it ran: that one finds its Ruby on PATH, as the benchmark
      # will. (Not on Windows, where a program is no shell script.)
      def by_name(ruby, env, dir, windows: Platform::WINDOWS)
        return env if windows || runner?(ruby)

        path = env.fetch("PATH") { ENV["PATH"] }
        found = Duel.find_program("ruby", path.to_s)
        return env if found && File.realpath(found) == File.realpath(ruby)

        FileUtils.mkdir_p(dir)
        named, ran = %w[ruby ran].map { |name| File.join(dir, name) } #: [String, String]
        ours = env.merge("PATH" => [dir, path].compact.join(File::PATH_SEPARATOR))
        script(named, ": > #{Shellwords.escape(ran)}")
        begin
          Spawn.open3(:capture3, ours.merge("RUBYOPT" => nil), ruby, "--disable-gems", "-e", "")
        rescue SystemCallError # (Its workers say why, as they don't start.)
          return env
        end
        return env if File.exist?(ran)

        script(named, "exec #{Shellwords.escape(ruby)} \"$@\"")
        ours
      end

      # Writes a shell script of +command+ to +path+.
      def script(path, command)
        File.write(path, "#!/bin/sh\n#{command}\n")
        File.chmod(0o755, path)
      end

      # What undoes what Bundler set in the environment, where the runner is
      # under it: each variable of BUNDLERS as it was before (nil, where it
      # wasn't set). What else changed since isn't Bundler's, and the PATH
      # keeps the bundle's programs.
      def unbundled(env = ENV)
        return {} unless defined?(::Bundler)

        before = Bundler.unbundled_env
        (env.keys | before.keys).select { |name| BUNDLERS.match?(name) && !env[name].eql?(before[name]) }.to_h { |name| [name, before[name]] }
      end

      # The Ruby +version+ names, as a version file does: the runner's own,
      # if it's that one (see #runner_asked?: installed where no manager
      # looks, by CI's setup step, say), or the first manager's that has
      # it, or nil.
      def installed(version)
        return RbConfig.ruby if runner_asked?(version)

        MANAGERS.each_value do |manager|
          prefix = manager.call(version)
          # (JRuby's may have no bin/ruby, and on Windows, each is a .exe.)
          ruby = prefix && PROGRAMS.map { |program| File.join(prefix, "bin", program) }.find { |path| File.executable?(path) }
          return ruby if ruby
        end
        nil
      end

      # The nearest version file, from +root+ up, that names a Ruby, and the
      # version it names: [file, version], or nil.
      def requested(root)
        dir = File.expand_path(root)
        loop do
          VERSION_FILES.each do |name|
            file = File.join(dir, name)
            version = (read(file) if File.file?(file))
            return [file, version] if version
          end
          return if dir == (dir = File.dirname(dir))
        end
      end

      # The version of Ruby a version file names, or nil (a .tool-versions
      # of other tools, say).
      def read(file)
        text = File.read(file)
        case File.basename(file)
        when ".ruby-version" then text.split.first
        when ".tool-versions" then text[/^ruby[ \t]+(\S+)/, 1]
        else
          # (mise.toml's [tools], up to the next table: ruby = "3.4",
          # ruby = ["3.4"], or ruby = { version = "3.4" }.)
          tools = text.partition(/^\[tools\]/).last.split(/^\[/).first
          tools&.[](/^[ \t]*"?ruby"?[ \t]*=[ \t]*[\[{]?[ \t]*(?:version[ \t]*=[ \t]*)?"([^"]+)"/, 1)
        end
      end

      # Where chruby has +version+: the Ruby of that name, or else the last
      # (by name) whose name has it in it.
      def chruby(version)
        dirs = CHRUBY.flat_map { |rubies| Dir.glob(File.join(rubies, "*")) }
        dirs.find { |dir| File.basename(dir) == version } || dirs.reverse.find { |dir| File.basename(dir).include?(version) }
      end

      # Whether +version+, as a version file names it, is the runner's own
      # Ruby (by its +engine+ and its +engine_version+), as the managers
      # match one: with or without "ruby-" for CRuby (a bare version is
      # CRuby's), with its engine's name for another ("jruby-10.1.2.0",
      # "truffleruby+graalvm-24.1.0"), and exactly or by its first parts
      # ("3.4" for 3.4.11, as mise and chruby take it). A development
      # version's has a suffix ("jruby-10.1.4.0-SNAPSHOT").
      def runner_asked?(version, engine: RUBY_ENGINE, engine_version: RUBY_ENGINE_VERSION)
        match = /\A(?:([a-z]+)(?:\+[^-]+)?-)?(\d[\w.-]*)\z/.match(version)
        return false unless match

        name, number = match.captures
        (name || "ruby") == engine && (engine_version == number || engine_version.start_with?("#{number}."))
      end

      # What a command prints, or nil if it fails (or isn't there).
      def command(*command)
        out, _, status = Spawn.open3(:capture3, *command)
        out.strip if status.success?
      rescue SystemCallError
        nil
      end

      private

      # The Ruby the nearest version file names (see #requested and
      # #installed), or the runner's, if there's no version file.
      def from_version_file(root, name)
        requested = requested(root)
        return RbConfig.ruby unless requested

        file, version = requested
        installed(version) || raise(Error, "the #{name}'s #{file} asks for Ruby #{version}, which isn't installed with rbenv, chruby, mise or " \
          "asdf: install it, or set c.ruby in .duel.rb")
      end
    end
  end
end
