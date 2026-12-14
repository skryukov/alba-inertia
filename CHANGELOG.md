# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog],
and this project adheres to [Semantic Versioning].

## [Unreleased]

## [0.2.0] - 2026-12-14

### Added

- Live props with a symbol or callable stream source and optional throttle on Inertia Rails 3.24+.
  Use `live` alone or with `defer`, `optional`, `once`, `always` or `cache`. (#16, #23)

### Changed

- Require Alba 3.6.0 or newer so controller assigns are treated as a single hash.
  See the [upgrade guide](README.md#upgrading-from-01x) for migration examples.
- Unknown or conflicting top-level Inertia prop types now raise `ArgumentError` when the resource loads. (#13)
- `to_inertia` now raises `ArgumentError` for value-dependent `if:` conditions,
  custom `select`, `on_error :ignore` and error handler blocks on page resources.
  Use an `if:` condition that takes only the record to omit a prop. (#12)
- `to_inertia` serializes each item in a collection and preserves its Inertia prop options.
  If a resource summarizes the collection itself, pass it in a hash (for example,
  `SummaryResource.new({cards: cards})`) and read the collection from that field.

### Fixed

- When `on_error :nullify` handles a failed `if:` condition, the prop now bypasses
  cached and once values and skips live subscriptions. (#22)
- Forward `rescue` on deferred props, `append` and `prepend` on merge and deferred props,
  and the top-level `wrapper` option on scroll props. (#20)
- `to_inertia` omits fields rejected by `if:` or `within:` from props and metadata,
  and honors `on_nil` and `on_error :nullify` during lazy evaluation. (#12)
- Attributes and association aliases declared with string names now keep
  their Inertia options.
- Typelizer now marks deferred scroll props with nested options and props declared
  with `optional: {}` or `defer: {}` as optional. (#21)
- `to_inertia` now builds declared props when the resource object is `nil`.
  Props that call a missing method on `nil` raise `NoMethodError` when evaluated. ([@schodevio])

## [0.1.4] - 2026-04-21

### Added

- Support for `InertiaRails.cache` props. ([@skryukov])
- Support for deferred scroll props. ([@nickpellant])
- Respect configured `transform_keys` on top-level prop keys. ([@bknoles])

### Changed

- Compatibility with InertiaRails 3.19.0+ load path. ([@bknoles])

## [0.1.3] - 2025-12-08

### Added

- Support for `InertiaRails.once`. ([@skryukov])

## [0.1.2] - 2025-12-08

### Added

- Support for `InertiaRails.scroll`. ([@skryukov])
- Add `serializer_params` option to `render_inertia` and `inertia_serializer_params` controller method for passing params to serializers. ([@skryukov])

## [0.1.1] - 2025-11-05

### Added

- Add `on_missing_serializer` configuration option to control behavior when serializer/resource classes are not found. ([@skryukov])
  Options: `:ignore` (default), `:log`, `:raise`, or a custom callable (proc/lambda)

### Fixed

- Namespaced controller serializers discovery (`Foo::BarController#baz` => `Foo::BarBazResource`/`Foo::BarBazSerializer`). ([@skryukov])

## [0.1.0] - 2025-11-04

### Added

- Initial release ([@skryukov])

[@bknoles]: https://github.com/bknoles
[@nickpellant]: https://github.com/nickpellant
[@schodevio]: https://github.com/schodevio
[@skryukov]: https://github.com/skryukov

[Unreleased]: https://github.com/skryukov/alba-inertia/compare/v0.2.0...HEAD
[0.2.0]: https://github.com/skryukov/alba-inertia/compare/v0.1.4...v0.2.0
[0.1.4]: https://github.com/skryukov/alba-inertia/compare/v0.1.3...v0.1.4
[0.1.3]: https://github.com/skryukov/alba-inertia/compare/v0.1.2...v0.1.3
[0.1.2]: https://github.com/skryukov/alba-inertia/compare/v0.1.1...v0.1.2
[0.1.1]: https://github.com/skryukov/alba-inertia/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/skryukov/alba-inertia/commits/v0.1.0

[Keep a Changelog]: https://keepachangelog.com/en/1.0.0/
[Semantic Versioning]: https://semver.org/spec/v2.0.0.html
