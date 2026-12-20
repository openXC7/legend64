// The Lumiere GPU's settings for this board (compute): the names and the minimal form are that project's (its
// config/compute-fpga-test-minimal.mk, zlib licence); see README.md, "The GPU".
`ifndef ATG_CONFIG_VH
`define ATG_CONFIG_VH
`define CFG_USE_PRESET_DEFAULTS 1
`define CFG_TARGET_ASIC 0
`define CFG_USE_NOC_FABRIC 0
`define CFG_NSU 1
`define CFG_HAS_VF 0
`define CFG_HAS_RX 0
`define CFG_HAS_TU 0
`define CFG_HAS_ROP 0
`define CFG_HAS_DISP 0
`define CFG_HAS_BLT 1
`define CFG_SU_NPHYS 4
`define CFG_SU_GRP_W 3
`define CFG_SU_NWARPS 4
`define CFG_SU_NREGS 32
`define CFG_SU_LDS_KB 1
`define CFG_ENABLE_MSAA 0
`define CFG_MSAA_SAMPLES 1
`define CFG_ENABLE_EARLY_Z 0
`define CFG_COARSE_SCAN 0
`define CFG_RX_ENABLE_CPOLY 0
`define CFG_ENABLE_BC 0
`define CFG_ENABLE_ETC2 0
`define CFG_ENABLE_ANISO 0
`define CFG_ENABLE_SEAMLESS_CUBE 0
`define CFG_ENABLE_FP_FILTER 0
`define CFG_ENABLE_ARRAY 0
`define CFG_ENABLE_TRILINEAR 0
`define CFG_TU_ENABLE_BILINEAR 0
`define CFG_TU_ENABLE_MIPMAP 0
`define CFG_ENABLE_3D_CUBE 0
`define CFG_TU_L1_BANKS 4
`define CFG_TU_L1_CACHE_KB 2
`define CFG_TU_ENABLE_FFILT 0
`define CFG_FMT_ENABLE_RGB565 0
`define CFG_FMT_ENABLE_DEPTH24_S8 0
`define CFG_FMT_ENABLE_DEPTH32F 0
`define CFG_FMT_ENABLE_DEPTH16 0
`define CFG_ROP_ENABLE_FBLEND 0
`define CFG_ROP_ENABLE_PACK 0
`define CFG_BLT_ENABLE_SCALE 0
`define CFG_BLT_ENABLE_BLEND 0
`define CFG_BLT_ENABLE_TILE 0
`define CFG_ROP_MRT_COUNT 1
`define CFG_GPU_VA_BITS 32
`define CFG_HOST_PA_BITS 40
`define CFG_CP_AUTONOMOUS_MMU 1
`define CFG_CP_USE_RV32_CORE 1
`define CFG_MC_ENABLE_PROT 0
`define CFG_MC_L2_CACHE_KB 0
`define CFG_MC_L2_WAYS 2
`define CFG_VF_CACHE_LINES 2
`define CFG_DC_ENABLE_CURSOR 0
`endif
