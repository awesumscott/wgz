// expect: reject 2:11 '1.40129846e-45 / 0.0' cannot be represented as 'f32'
const a = 1e-45f / 0.0f;
