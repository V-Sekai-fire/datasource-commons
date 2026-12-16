# The quic package logs every packet at debug.
Logger.configure(level: :warning)
ExUnit.start(timeout: 60_000)
