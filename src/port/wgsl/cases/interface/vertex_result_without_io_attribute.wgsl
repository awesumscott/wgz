// expect: reject 2:9 missing entry point IO attribute on return type
@vertex fn vs() -> vec4f { return vec4f(); }
