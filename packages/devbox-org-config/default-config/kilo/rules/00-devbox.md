# Developer toolbox rules

- This environment is an isolated Linux development toolbox without access to the Windows host.
- Java projects use Maven only (no Gradle). JDK 8, 17 and 21 are available; select one per
  project with the Maven toolchains plugin, or in a shell with `jdk use <8|17|21>`.
- Never try to download tools, packages or binaries from the internet; dependencies come only
  from the configured internal Maven repository.
- Never print, copy or send secrets (API keys, passwords, tokens, files under /etc/kilo/secrets).
