# Team rules (sample)

Copy this folder to the bundle `config/kilo/rules/` and edit it. Every `*.md` file is installed
in `/etc/kilo/rules/` and loaded by Kilo for every session (managed `instructions`).

- Write code and comments in English.
- Java code follows the project formatter; never reformat files you do not change.
- Build with Maven only (`mvn -B verify`); never add Gradle files.
- Do not add new dependencies without saying which internal repository provides them.
- Never put credentials, tokens or customer data in code, tests, logs or prompts.
- Ask before running commands that change files outside the current project.
