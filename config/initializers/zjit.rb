# ZJIT serves requests about as fast as YJIT, which Rails enables by default,
# and leaves less memory in use once Puma has warmed up. Only one JIT can run
# in a process, so YJIT has to stay off.
Rails.application.config.yjit = false
Rails.application.config.after_initialize { RubyVM::ZJIT.enable }
