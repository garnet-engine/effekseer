
`Benediction_Distortion_Sprite.efk` retains the distortion sprite and its three
ancestors from the pinned upstream `Dev/Cpp/Test/Resource/Benediction.efk`.
The root and ancestor child counts were narrowed and the render priority
table made contiguous. The runtime version, animation, and dependency paths
are unchanged. The spec supplies a flat, linear test texture for its signed
displacement channels.

`TriggerLaser.efkefc` is the upstream trigger example, unchanged. Trigger 0
fires its laser; the specs supply white textures for its three color maps.

`dynamic_inputs.efkefc` is `square_r.efkefc` with one dynamic equation that
sets the sprite's maximum generation count from dynamic input 0 (default 2).
Regenerate it with `crystal run spec/fixtures/dynamic_inputs.cr -- --write`;
the script's header lists the exact patch, and `spec/metadata_spec.cr` checks
that the script reproduces the committed bytes. The upstream effect that uses
dynamic inputs lives in an unlicensed test-data repository, so it isn't
copied.
