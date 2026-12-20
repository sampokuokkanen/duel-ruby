# frozen_string_literal: true

require_relative "stats"

module Duel
  # How a benchmark warmed up in a new process on one runtime (see
  # RuntimeLane#warm_up): how long each lap of it took (of as many
  # iterations on each runtime), from its first iteration on, in
  # nanoseconds (+laps+), and whether it got steady (+steady+), or else the
  # time for it ran out.
  # @api private
  WarmUp = Struct.new(:laps, :steady)

  class WarmUp
    # It's warm from the first SMOOTH laps in a row whose median is WITHIN
    # its steady lap: a pause slows one, and more than that is noise.
    SMOOTH = 5
    WITHIN = 1.05

    # The last laps, whose median is its steady lap: some of the last
    # window of them (see Lane#settle), however long a lap is.
    LAST = 200

    NS = 1e9

    # What a runtime's processes say together, the median of them: the
    # +seconds+ it took to get warm (0.0: at once), or where one didn't
    # (+steady+ is false), had, how many times slower it was until then
    # (+slowdown+, or nil), whether it's +faster+ than the first runtime
    # once warm, and the seconds it then runs until it's +ahead+ of it (or
    # nil, also where the processes don't agree that it's faster).
    Summary = Struct.new(:seconds, :steady, :slowdown, :faster, :ahead)

    # The Summary of +each+, a runtime's WarmUps, next to +others+, the
    # first runtime's, where it's +faster+ once warm.
    def self.summary(each, others, faster:)
      steady = each.all?(&:steady)
      seconds = Stats.median(each.map { |one| steady ? one.seconds : one.taken })
      slowdown = each.filter_map(&:slowdown) if steady && seconds.positive?
      ahead = each.zip(others).filter_map { |one, other| one.ahead_of(other) if faster && other }
      Summary.new(seconds, steady, (Stats.median(slowdown) if slowdown), faster, (Stats.median(ahead) if ahead.size == each.size))
    end

    # How long a lap takes once it's warm, in nanoseconds.
    def steady_lap = @steady_lap ||= Stats.median(laps.last(LAST))

    # How long it ran, in seconds.
    def taken = laps.sum / NS

    # How many laps it took to get there.
    def cold = @cold ||= laps.each_cons(SMOOTH).find_index { |each| Stats.median(each) <= steady_lap * WITHIN } || 0

    # How long that was, in seconds.
    def seconds = laps.first(cold).sum / NS

    # How many times slower than once it's warm it was until then, or nil
    # where it was warm at once.
    def slowdown = (laps.first(cold).sum.fdiv(cold * steady_lap) if cold.positive?)

    # How long this runs, from its first iteration, until it has done as
    # much as +other+, a runtime that's slower once warm, does in as long:
    # it has made up for its warm-up. Its laps after the last are as long
    # as its steady one. nil where it isn't any faster.
    def ahead_of(other)
      gain = other.steady_lap - steady_lap
      return unless gain.positive?

      most = [laps.size, other.laps.size].max
      taken = behind = 0.0
      ahead = 0.0 #: Float?
      most.times do |i|
        mine = laps.fetch(i) { steady_lap }
        taken += mine
        behind += mine - other.laps.fetch(i) { other.steady_lap }
        # (Not in one expression: JRuby 10.1 makes `ahead || taken unless`
        # nil.)
        if behind.positive?
          ahead = nil
        else
          ahead ||= taken
        end
      end
      ahead ||= taken + ((behind / gain).ceil * steady_lap)
      ahead / NS
    end
  end
end
