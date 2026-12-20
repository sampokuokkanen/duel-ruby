# frozen_string_literal: true

require "fileutils"
require_relative "rubies"
require_relative "spawn"
require_relative "worker_process"

module Duel
  # What a benchmark's process takes on a runtime (see RuntimeLane#weigh):
  # its resident memory, in bytes (+resident+), without what Duel itself
  # takes in it, and how much of it is for the machine code that the JIT
  # made (+code+), where the Ruby tells it, or why it couldn't be measured
  # (+error+).
  # @api private
  Footprint = Struct.new(:resident, :code, :error)

  class Footprint
    # What a Ruby with nothing to do runs, until its input ends: it says
    # its process's number (the one started may be a script).
    IDLE = "$stdout.puts(Process.pid); $stdout.flush; $stdin.read"

    # The memory that Duel itself takes in a worker of +version+, a Side:
    # what one that loads no code and no benchmark takes, less what its
    # Ruby does with nothing to do. +dir+ is for its socket, and it's
    # started within +timeout+ seconds.
    def self.duels(version, dir, timeout:)
      env = version.with_options
      empty = File.join(dir, "empty")
      FileUtils.mkdir_p(empty)
      worker = WorkerProcess.new("#{version.label}-0", empty, empty, dir, config_path: nil, env:, timeout:, ruby: version.ruby, engine: version.engine,
        gc: :between_samples)
      begin
        [worker.resident.to_i - idle(version.ruby, version.engine, env), 0].max
      ensure
        worker.stop
      end
    end

    # The resident memory of +ruby+ (whose engine is +engine+), with +env+
    # and nothing to do: 0 where it can't be told.
    def self.idle(ruby, engine, env)
      env = Rubies.worker_environment(env, engine, gc: :between_samples)
      child, input, output = Spawn::STARTER.piped(env, [*Rubies.launch(ruby, engine, env), "-e", IDLE])
      begin
        pid = output.gets or raise Failed, "#{ruby} didn't start"
        Native::Memory.reader(Integer(pid))&.resident.to_i
      ensure
        input.close
        child.stop(WorkerProcess::STOP_WAIT)
        output.close
      end
    end
  end
end
