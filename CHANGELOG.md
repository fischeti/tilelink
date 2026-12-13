# Changelog

## [0.2.0](https://github.com/fischeti/tilelink/compare/v0.1.0...v0.2.0) (2026-12-13)


### ⚠ BREAKING CHANGES

* the `TL_ASSERT_NO_BIND` define is gone. Enable the `assert` feature instead of `checks` to get `tl_assert` without the binds.

### Features

* add `tl_isolate` to cut a slave off the bus, e.g. while it is reset or powered down ([066c6c2](https://github.com/fischeti/tilelink/commit/066c6c2fbc01c28286a6cf5fab90b94b2eab2ac3))
* add an `assert` feature for `tl_assert` without the binds ([31e733b](https://github.com/fischeti/tilelink/commit/31e733b9e0f9cfcf677bb6bb1ac448b0022ef0ab))
* add AXI4 config and struct macros, laid out like pulp-platform/axi's ([a80cd9b](https://github.com/fischeti/tilelink/commit/a80cd9b8b2a0106e02687919a8cb844782a01d64))
* add tl_from_axi, a bridge from an AXI4 master to TileLink ([b5925d0](https://github.com/fischeti/tilelink/commit/b5925d05fef81ec3d8b7c5970e89a5e547380162))
* add tl_to_axi, a bridge from TileLink to an AXI4 slave ([1c2e5eb](https://github.com/fischeti/tilelink/commit/1c2e5eb7a3fa3a3a784c5c0b8e8d8a1f01d4c4a0))
* tl_assert can take one side's rules as assumptions, for formal proofs ([c8fe3ad](https://github.com/fischeti/tilelink/commit/c8fe3adcffaddb0626b18673c883d19a1a161d2e))
* **vip:** add `MaxAStall` to `tl_rand_master` and `RandSink` to `tl_rand_slave` ([f538fc8](https://github.com/fischeti/tilelink/commit/f538fc8f0da30f3c511bb54a340019f6921cd0da))
* **vip:** let `tl_rand_master` spread its window over several regions ([4d96821](https://github.com/fischeti/tilelink/commit/4d96821759f2bd2fb2333e3248dcae4ac16526e7))
* **vip:** name the request in `tl_scoreboard` errors ([2801b80](https://github.com/fischeti/tilelink/commit/2801b8013edaf45b08b5820d484a43be9e57fe87))


### Bug Fixes

* `tl_fragmenter` keeps a split Get's response in one sink and ends a large atomic's response at its last beat ([158d8bb](https://github.com/fischeti/tilelink/commit/158d8bbf76e96ddbefef93bd32d1124ab1698dcd))
* no Verilator UNOPTFLAT warning from `tl_mux` and `tl_atomics` before a same-cycle slave ([d548b90](https://github.com/fischeti/tilelink/commit/d548b9030c9237d5365a4d43955ae9003d31e762))
* **syn:** time each clock's ports only by that clock ([7298d28](https://github.com/fischeti/tilelink/commit/7298d28bd6a079d17a375e89e77a96c03f5f0140))

## 0.1.0 (2026-11-29)


### ⚠ BREAKING CHANGES

* remove `NumCuts` from `tl_xbar`
* describe each link by a shape and a contract in `tl_cfg_t`
* replace common_cells with chlotzli

### Features

* add `AtomicSize` to `tl_cfg_t` ([ea97de4](https://github.com/fischeti/tilelink/commit/ea97de4d36b771a1556046cf5110ee7b378555e3))
* add `Level` and `MaxSize` to the link config ([421646d](https://github.com/fischeti/tilelink/commit/421646d264109bc8b4873484b74bcf81f0069f92))
* add `tl_atomics` ([9cb41c2](https://github.com/fischeti/tilelink/commit/9cb41c25ceb731993a7facf901a0409d7a7c83f6))
* add `tl_demux` ([aaf4540](https://github.com/fischeti/tilelink/commit/aaf454085a66853c730a419a59516bac14f5d251))
* add `tl_downsizer` ([a060e8c](https://github.com/fischeti/tilelink/commit/a060e8c429a4139cace9eb5feab7ee40b70e247c))
* add `tl_err_slv` ([80299bb](https://github.com/fischeti/tilelink/commit/80299bb2a1274852123752b33bbfa1f6d3148d6b))
* add `tl_fifo` and `tl_cdc` ([b51b782](https://github.com/fischeti/tilelink/commit/b51b78257eedf21132ac8661d9e90be69e49473b))
* add `tl_fragmenter` ([9cddaa6](https://github.com/fischeti/tilelink/commit/9cddaa6008df7ba161110ee93b631fb16ec3bd3f))
* add `tl_mux` ([dc2ae27](https://github.com/fischeti/tilelink/commit/dc2ae2741726f8bf4ad8e56cf83a8122f8617009))
* add `tl_source_remap` ([93b4e79](https://github.com/fischeti/tilelink/commit/93b4e79df1ff0e108cadd02539ce0129af8e68d1))
* add `tl_to_mem` ([cdd785d](https://github.com/fischeti/tilelink/commit/cdd785d6cd16ccf34f891cd8f8aad224a4598640))
* add `tl_uh_to_ul` and `tl_hint_term` ([cd1ea32](https://github.com/fischeti/tilelink/commit/cd1ea32e9135a555a88b4ab05dfc20c1be91b55d))
* add `tl_upsizer` ([347d004](https://github.com/fischeti/tilelink/commit/347d004de98cc75993b472e6c67020fc5c1a7a73))
* add `tl_width_conv` ([df3d44a](https://github.com/fischeti/tilelink/commit/df3d44ad5ffc53f1129ef657b4bacd97b6edd260))
* add `tl_xbar` ([2966d84](https://github.com/fischeti/tilelink/commit/2966d847b6fb6fcdc43162fe32920003b257424f))
* add an ASAP7 synthesis flow ([145141b](https://github.com/fischeti/tilelink/commit/145141b8c9a189a1adb9be807e2e39e18f8ac537))
* add initial `tl_cut` module ([824ae51](https://github.com/fischeti/tilelink/commit/824ae5199c58470e436164d04ffdea6363aff16c))
* check `Cfg` with `CHL_STATIC_ASSERT` in every module ([ad76673](https://github.com/fischeti/tilelink/commit/ad766733e44a5b78311b2daaa9683e78116c0520))
* check atomics in `tl_scoreboard` ([7f18512](https://github.com/fischeti/tilelink/commit/7f1851297d4725d13cfedbf371c1197df11415cf))
* deny atomics larger than `MaxSize` in `tl_fragmenter` ([a667d74](https://github.com/fischeti/tilelink/commit/a667d74d28fb0f4b413f861d704296dc7e3f9f9a))
* describe each link by a shape and a contract in `tl_cfg_t` ([456c85c](https://github.com/fischeti/tilelink/commit/456c85c63850c24fe4b95b2cf52a7b6554323b20))
* **dv:** add `AddrBase` and `MaxDStall` to `tl_rand_master` ([47259ea](https://github.com/fischeti/tilelink/commit/47259eae61fe197c987efd0c17f7439a9b83a41a))
* **dv:** bind `tl_assert` onto every TileLink module port ([90bbf88](https://github.com/fischeti/tilelink/commit/90bbf88f67767e981d68bc14afac2e2cea0b880e))
* **dv:** let tests change `tl_rand_master`'s D stall at run time ([f147770](https://github.com/fischeti/tilelink/commit/f14777032b81bbece3a2a581b7289b2f7dbef2e6))
* **dv:** match scoreboard responses by source ([c8b7a33](https://github.com/fischeti/tilelink/commit/c8b7a339937031336fa6ddca4c29f64d23f23589))
* hold only overlapping Puts during a `tl_atomics` atomic ([7a103cf](https://github.com/fischeti/tilelink/commit/7a103cfc05aeef9b08d7830bc031f2758fb6dc14))
* let `tl_atomics` start an atomic with Gets in flight ([fe12dc2](https://github.com/fischeti/tilelink/commit/fe12dc2f793474d57eea1ad0b5ae1c60c83cacd5))
* pass bursts through `tl_atomics` ([f318e53](https://github.com/fischeti/tilelink/commit/f318e53e99cd4b8e74341e1ff97789f170db3e62))
* remove `NumCuts` from `tl_xbar` ([c47c255](https://github.com/fischeti/tilelink/commit/c47c2551ae299a0c41bb05b0bdac7ad58e3260c4))
* **tl_cut:** add `NumCuts` parameter ([c397833](https://github.com/fischeti/tilelink/commit/c397833ee0f2e898e7f37cd09587c146dbec9dcd))


### Bug Fixes

* don't append slang flist ([a8680e7](https://github.com/fischeti/tilelink/commit/a8680e7d5e9d6960c65bfd446f12dcd741021307))
* **dv:** make `tl_sim_mem` pass lint ([dc063b2](https://github.com/fischeti/tilelink/commit/dc063b2aa7c3085907664a7f16d81597d88bdf91))
* **intf:** add missing  signal ([17a2c69](https://github.com/fischeti/tilelink/commit/17a2c69abc290c927ceb901668239a483517fe29))
* let time pass while `tl_rand_master` looks for a free address ([4bc5d87](https://github.com/fischeti/tilelink/commit/4bc5d8754ff2b79ab3e3e54935b0ae503dd0d1b7))
* send a directed request and take its response at once ([ed6b903](https://github.com/fischeti/tilelink/commit/ed6b90352596f5a978986a89a793bdea942dd727))


### Performance Improvements

* compute atomics in place in `tl_atomics` ([f47706e](https://github.com/fischeti/tilelink/commit/f47706e132e64595a467a9994a6a09b491be019a))


### Build System

* replace common_cells with chlotzli ([508a887](https://github.com/fischeti/tilelink/commit/508a88727c2944651e7b28167350525d6569d505))
