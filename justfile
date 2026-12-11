# glitchtip-swift tasks

# List available commands
default:
    @just --list

# Debug build
build:
    swift build

# Run the tests
test:
    swift test

# Lint Swift; fails on any drift
lint:
    find Sources Tests -name '*.swift' -print0 | xargs -0 xcrun swift-format lint --strict

# Format Swift in place
format:
    find Sources Tests -name '*.swift' -print0 | xargs -0 xcrun swift-format format --in-place
