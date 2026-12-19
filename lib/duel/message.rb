# frozen_string_literal: true

module Duel
  # What the runner and a worker say to each other, over the worker's
  # socket: plain Hashes, Arrays, Strings, numbers, true, false and nil,
  # marshaled. Not JSON: the worker would load json before it loads the
  # version it measures, and in json's own repository, every baseline
  # worker would load the candidate's json first, and the baseline's
  # over it. Marshal is Ruby's own, with nothing to load (so a version's
  # code is the first of it the worker loads), and it keeps a String's
  # encoding. (Both ends are Duel's own processes, and the socket is in
  # the run's own directory.)
  # @api private
  module Message
    # What +error+ is, and what it says (see .text).
    # (An error's class may have a #message of its own, which may be no
    # String, or raise.)
    def self.why(error)
      said = begin
        text(error.message.to_s)
      rescue => e
        "(its message raised #{e.class})"
      end
      "#{error.class}: #{said}"
    end

    # +string+ in UTF-8, with a mark in place of each byte that can't be:
    # an error may say anything, in any encoding, and reports are JSON and
    # Markdown, which take nothing else.
    def self.text(string)
      bytes = string.dup.force_encoding(Encoding::UTF_8)
      # (What's read from a process or a file is US-ASCII where the locale is
      # C, as a container's often is, whatever it's in.)
      return bytes.scrub if [Encoding::BINARY, Encoding::US_ASCII].include?(string.encoding)

      begin
        string.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
      rescue EncodingError # (Ruby can't convert every encoding: UTF-7, say.)
        bytes.scrub
      end
    end

    # Sends +message+ over +io+.
    def self.write(io, message) = io.write(Marshal.dump(message))

    # The next message over +io+, or nil once the other end has closed it.
    def self.read(io)
      Marshal.load(io)
    rescue EOFError
      nil
    end
  end
end
