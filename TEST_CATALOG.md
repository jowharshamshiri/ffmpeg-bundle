# Rust Test Catalog

**Total Tests:** 14

**Numbered Tests:** 14

**Unnumbered Tests:** 0

**Numbered Tests Missing Descriptions:** 0

**Numbering Mismatches:** 0

All numbered test numbers are unique.

This catalog lists all tests in the Rust codebase.

| Test # | Function Name | Description | File |
|--------|---------------|-------------|------|
| test999 | `test999_avrational_is_two_ints_no_padding` | / AVRational must be POD-compatible with ffmpeg's struct (two / `int` fields, no padding) so we can pass it by value across / the FFI boundary. If a future Rust ABI change ever broke this / invariant, the call sites would silently corrupt frame-rate / math; this test pins it down. | src/lib.rs:656 |
| test21910 | `test21910_the_identity_is_the_same_everywhere` | TEST21910: the identity is these exact characters. The digest is written down, not computed, so a change of Rust release, machine or this code that moved it would fail here. | bundle-archive/tests/archive.rs:115 |
| test21911 | `test21911_a_recipe_is_its_lines` | TEST21911: a recipe checked out with Windows line endings is the same recipe, and one with a changed line is not. | bundle-archive/tests/archive.rs:127 |
| test21912 | `test21912_a_sysroot_is_its_headers` | TEST21912: a sysroot is known by its headers, wherever it is, and a flag beside it is kept. | bundle-archive/tests/archive.rs:141 |
| test21913 | `test21913_a_stale_pin_is_not_linked` | TEST21913: a build links the archive of its own target, version and recipe. One pinned from another recipe is not taken, and the reason names what differs. | bundle-archive/tests/archive.rs:163 |
| test21914 | `test21914_an_archive_fits_the_system_it_was_made_for` | TEST21914: an archive is linked by a build for the system it was made for or a newer one, and by none that asks for something it was not compiled with. | bundle-archive/tests/archive.rs:179 |
| test21915 | `test21915_a_pin_is_whole_or_refused` | TEST21915: a pin that is not whole is refused, naming the key. | bundle-archive/tests/archive.rs:200 |
| test21916 | `test21916_an_archive_is_downloaded_once` | TEST21916: an archive is downloaded once for a machine and is there whole afterwards, with no network. | bundle-archive/tests/archive.rs:221 |
| test21917 | `test21917_a_wrong_checksum_is_refused` | TEST21917: a download that is not the pinned archive stops the build, naming the file and both digests, and leaves nothing to be linked later. | bundle-archive/tests/archive.rs:238 |
| test21918 | `test21918_an_archive_can_be_put_in_place_by_hand` | TEST21918: with no network the build stops, saying where the file goes, what it is and how to build from source; the file put there is used, and checked like a download. | bundle-archive/tests/archive.rs:259 |
| test21919 | `test21919_a_home_path_is_not_released` | TEST21919: an archive that names a path under a home folder is not made, on any platform's spelling of one, and neither is one with no licences. | bundle-archive/tests/archive.rs:280 |
| test21920 | `test21920_packing_is_repeatable` | TEST21920: the same tree is the same archive. | bundle-archive/tests/archive.rs:304 |
| test21921 | `test21921_the_cache_is_the_machines` | TEST21921: the machine's archives are where the variable says, or in the user's cache folder, and a relative path is refused by name. | bundle-archive/tests/archive.rs:349 |
| test21922 | `test21922_the_packer_writes_the_pin` | TEST21922: the release command's packer names the archive by what is in it, and writes the pin a build then takes it by. An archive compiled against its builder's own C library is not made. | bundle-archive/tests/archive.rs:317 |
---

*Generated from Rust source tree*
*Total tests: 14*
*Total numbered tests: 14*
*Total unnumbered tests: 0*
*Total numbered tests missing descriptions: 0*
*Total numbering mismatches: 0*
