# AI Development Policy

## Philosophy

FreePascalOS is an AI-first operating system project developed through artificial intelligence under human direction, supervision, and verification.

The project embraces artificial intelligence as a primary means of software engineering and recognizes its potential to accelerate the development of complex software systems.

Contributions may be manually written, AI-assisted, or entirely AI-generated. No preference is given to a contribution based solely on how its code was produced.

All contributions are evaluated on their technical merits, correctness, performance, security, architectural consistency, and maintainability.

## Model Selection

Contributors are strongly encouraged to utilize frontier-class AI models with advanced reasoning, software engineering, and agentic development capabilities.

Where available, higher reasoning-effort settings should be preferred for complex engineering tasks.

Particular emphasis should be placed on model capability when developing:

- Kernel subsystems.
- Hardware abstraction layers.
- Device drivers.
- Memory management systems.
- Synchronization and concurrency mechanisms.
- Cryptographic implementations.
- Networking and security-sensitive components.
- Compiler, runtime, and ABI-related functionality.

Lower-capability models may be appropriate for straightforward or repetitive tasks but are discouraged for complex systems engineering.

The project does not mandate a particular AI provider, model, subscription, or development environment.

## Human Direction and Accountability

Artificial intelligence may perform implementation, debugging, refactoring, documentation, testing, and architectural analysis.

However, contributors remain responsible for the changes they submit, regardless of the degree of AI involvement.

Contributors must understand the intended behavior, architectural implications, and relevant limitations of their changes and be capable of addressing issues identified during review.

The ability to generate code does not establish its correctness.

## Testing and Verification

All functional contributions must undergo appropriate testing before submission.

Contributors are expected to:

- Compile affected components using the supported toolchain.
- Execute and verify the affected functionality.
- Run applicable existing tests.
- Introduce regression tests where appropriate.
- Verify relevant error conditions and edge cases.
- Document known limitations and untested functionality.

AI agents are permitted and encouraged to perform testing, provided that tests are actually executed and their results are reviewed.

Successful compilation alone does not constitute sufficient verification.

Claims of correctness made by an AI model must not be accepted as a substitute for empirical testing.

Kernel, HAL, driver, and system library changes should be tested within FreePascalOS using QEMU or appropriate physical hardware.

## Architectural Integrity

AI-generated implementations must respect the established architecture, subsystem boundaries, coding conventions, and design objectives of FreePascalOS.

Contributors should provide AI systems with sufficient project context and relevant technical documentation to avoid incorrect assumptions, fabricated interfaces, unnecessary abstractions, and duplicated functionality.

Authoritative specifications, existing implementations, and observed system behavior take precedence over AI-generated assumptions.

## Security and Reliability

Changes affecting security, memory safety, hardware interaction, concurrency, data integrity, and privilege boundaries require additional scrutiny.

AI-generated implementations should be verified against authoritative technical specifications and subjected to appropriate functional and regression testing.

Where practical, independent review using another capable AI model or a separate review session is encouraged.

## Transparency

AI usage is an established and expected part of FreePascalOS development. Contributors are not required to disclose routine AI usage or provide private prompts and conversation histories.

Identifying the models and development tools used for substantial contributions is encouraged when it provides useful context for technical review.

Testing results and known limitations must be accurately represented.

## Licensing

AI-generated and AI-assisted contributions are subject to the same licensing requirements as all other contributions.

Contributors are responsible for ensuring that submitted material does not improperly reproduce third-party copyrighted code or introduce incompatible licensing obligations.

## Unacceptable Practices

The following practices are unacceptable:

- Submitting unreviewed or inadequately tested code.
- Falsifying or misrepresenting test results.
- Treating AI-generated assertions as verified technical facts.
- Introducing fabricated interfaces or technical specifications.
- Submitting excessive changes without adequate validation.
- Disregarding established architectural requirements.

## Maintainer Discretion

Maintainers reserve the right to reject contributions that fail to meet the project's technical and engineering standards.

The use of artificial intelligence, including entirely AI-generated implementations, is not in itself grounds for rejecting a contribution.

FreePascalOS embraces AI-driven software engineering while maintaining a commitment to technical rigor, empirical verification, and responsible development.
