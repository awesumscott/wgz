// expect: accept
// naga: reject  naga knows only some of the language features
requires readonly_and_readwrite_storage_textures, packed_4x8_integer_dot_product, unrestricted_pointer_parameters;
requires pointer_composite_access, uniform_buffer_standard_layout, subgroup_id, subgroup_uniformity;
requires texture_and_sampler_let, texture_formats_tier1, linear_indexing, immediate_address_space;
