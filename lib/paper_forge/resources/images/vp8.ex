defmodule PaperForge.Images.VP8 do
  @moduledoc """
  Pure-Elixir RFC 6386 VP8 keyframe decoder for lossy WebP (`VP8 `) images.

  Implements the VP8 intra-frame (keyframe) bitstream specification including:
  - Uncompressed frame header & start code validation
  - Boolean arithmetic decoder (RFC 6386 §7)
  - Segmentation, loop-filter parameters, multi-partition token streams, and
    dequantization tables
  - 16x16 luma, 4x4 `B_PRED` (all 10 modes), and 8x8 chroma intra prediction
  - Inverse Walsh-Hadamard transform (Y2) and exact integer inverse DCT
  - Normal and simple in-loop deblocking filters
  - BT.601 YUV 4:2:0 to 8-bit RGB conversion cropped to exact frame dimensions
  """

  import Bitwise

  @type decoded :: %{
          width: pos_integer(),
          height: pos_integer(),
          rgb_data: binary(),
          alpha_data: nil,
          has_alpha: false,
          color_space: :device_rgb,
          bits_per_component: 8
        }

  @type error_reason ::
          :invalid_webp_lossy
          | :unsupported_vp8_interframe
          | :truncated_vp8_frame

  # RFC 6386 §14.1 Quantization lookup tables
  @dc_qlookup {
    4,
    5,
    6,
    7,
    8,
    9,
    10,
    10,
    11,
    12,
    13,
    14,
    15,
    16,
    17,
    17,
    18,
    19,
    20,
    20,
    21,
    21,
    22,
    22,
    23,
    23,
    24,
    25,
    25,
    26,
    27,
    28,
    29,
    30,
    31,
    32,
    33,
    34,
    35,
    36,
    37,
    37,
    38,
    39,
    40,
    41,
    42,
    43,
    44,
    45,
    46,
    46,
    47,
    48,
    49,
    50,
    51,
    52,
    53,
    54,
    55,
    56,
    57,
    58,
    59,
    60,
    61,
    62,
    63,
    64,
    65,
    66,
    67,
    68,
    69,
    70,
    71,
    72,
    73,
    74,
    75,
    76,
    76,
    77,
    78,
    79,
    80,
    81,
    82,
    83,
    84,
    85,
    86,
    87,
    88,
    89,
    91,
    93,
    95,
    96,
    98,
    100,
    101,
    102,
    104,
    106,
    108,
    110,
    112,
    114,
    116,
    118,
    122,
    124,
    126,
    128,
    130,
    132,
    134,
    136,
    138,
    140,
    143,
    145,
    148,
    151,
    154,
    157
  }

  @ac_qlookup {
    4,
    5,
    6,
    7,
    8,
    9,
    10,
    11,
    12,
    13,
    14,
    15,
    16,
    17,
    18,
    19,
    20,
    21,
    22,
    23,
    24,
    25,
    26,
    27,
    28,
    29,
    30,
    31,
    32,
    33,
    34,
    35,
    36,
    37,
    38,
    39,
    40,
    41,
    42,
    43,
    44,
    45,
    46,
    47,
    48,
    49,
    50,
    51,
    52,
    53,
    54,
    55,
    56,
    57,
    58,
    60,
    62,
    64,
    66,
    68,
    70,
    72,
    74,
    76,
    78,
    80,
    82,
    84,
    86,
    88,
    90,
    92,
    94,
    96,
    98,
    100,
    102,
    104,
    106,
    108,
    110,
    112,
    114,
    116,
    119,
    122,
    125,
    128,
    131,
    134,
    137,
    140,
    143,
    146,
    149,
    152,
    155,
    158,
    161,
    164,
    167,
    170,
    173,
    177,
    181,
    185,
    189,
    193,
    197,
    201,
    205,
    209,
    213,
    217,
    221,
    225,
    229,
    234,
    239,
    245,
    249,
    254,
    259,
    264,
    269,
    274,
    279,
    284
  }

  # Trees & fixed probabilities (RFC 6386 §11)
  @mb_segment_tree {2, 4, 0, -1, -2, -3}
  @kf_ymode_tree {-4, 2, 4, 6, 0, -1, -2, -3}
  @kf_ymode_prob {145, 156, 163, 128}
  @uv_mode_tree {0, 2, -1, 4, -2, -3}
  @kf_uv_mode_prob {142, 114, 183}
  @bmode_tree {0, 2, -1, 4, -2, 6, 8, 12, -3, 10, -5, -6, -4, 14, -7, 16, -8, -9}

  # Map 16x16 ymode (0..3) to 4x4 bmode context
  @ymode_to_bmode {0, 2, 3, 1}

  # Coefficient bands & zigzag scan (RFC 6386 §13.3)
  @coeff_bands {0, 1, 2, 3, 6, 4, 5, 6, 6, 6, 6, 6, 6, 6, 6, 7}
  @zigzag {0, 1, 4, 8, 5, 2, 3, 6, 9, 12, 13, 10, 7, 11, 14, 15}

  # Extra-bit probability tables for DCT_CAT1..DCT_CAT6 (RFC 6386 §13.2)
  @pcat1 [159]
  @pcat2 [165, 145]
  @pcat3 [173, 148, 140]
  @pcat4 [176, 155, 140, 135]
  @pcat5 [180, 157, 141, 134, 130]
  @pcat6 [254, 254, 243, 230, 196, 177, 153, 140, 133, 130, 129]

  # Exact integer IDCT constants (RFC 6386 §14.4)
  @cospi8sqrt2minus1 20_091
  @sinpi8sqrt2 35_468

  # RFC 6386 §11.3 Keyframe 4x4 subblock mode probabilities: [above][left][0..8]
  @kf_bmode_probs {
    # above = 0 (B_DC_PRED)
    {
      {231, 120, 48, 89, 115, 113, 120, 152, 112},
      {152, 179, 64, 126, 170, 118, 46, 70, 95},
      {175, 69, 143, 80, 85, 82, 72, 155, 103},
      {56, 58, 10, 171, 218, 189, 17, 13, 152},
      {144, 71, 10, 38, 171, 213, 144, 34, 26},
      {114, 26, 17, 163, 44, 195, 21, 10, 173},
      {121, 24, 80, 195, 26, 62, 44, 64, 85},
      {170, 46, 55, 19, 136, 160, 33, 206, 71},
      {63, 20, 8, 114, 114, 208, 12, 9, 226},
      {81, 40, 11, 96, 182, 84, 29, 16, 36}
    },
    # above = 1 (B_TM_PRED)
    {
      {134, 183, 89, 137, 98, 101, 106, 165, 148},
      {72, 187, 100, 130, 157, 111, 32, 75, 80},
      {66, 102, 167, 99, 74, 62, 40, 234, 128},
      {41, 53, 9, 178, 241, 141, 26, 8, 107},
      {104, 79, 12, 27, 217, 255, 87, 17, 7},
      {74, 43, 26, 146, 73, 166, 49, 23, 157},
      {65, 38, 105, 160, 51, 52, 31, 115, 128},
      {87, 68, 71, 44, 114, 51, 15, 186, 23},
      {47, 41, 14, 110, 182, 183, 21, 17, 194},
      {66, 45, 25, 102, 197, 189, 23, 18, 22}
    },
    # above = 2 (B_VE_PRED)
    {
      {88, 88, 147, 150, 42, 46, 45, 196, 205},
      {43, 97, 183, 117, 85, 38, 35, 179, 61},
      {39, 53, 200, 87, 26, 21, 43, 232, 171},
      {56, 34, 51, 104, 114, 102, 29, 93, 77},
      {107, 54, 32, 26, 51, 1, 81, 43, 31},
      {39, 28, 85, 171, 58, 165, 90, 98, 64},
      {34, 22, 116, 206, 23, 34, 43, 166, 73},
      {68, 25, 106, 22, 64, 171, 36, 225, 114},
      {34, 19, 21, 102, 132, 188, 16, 76, 124},
      {62, 18, 78, 95, 85, 57, 50, 48, 51}
    },
    # above = 3 (B_HE_PRED)
    {
      {193, 101, 35, 159, 215, 111, 89, 46, 111},
      {60, 148, 31, 172, 219, 228, 21, 18, 111},
      {112, 113, 77, 85, 179, 255, 38, 120, 114},
      {40, 42, 1, 196, 245, 209, 10, 25, 109},
      {100, 80, 8, 43, 154, 1, 51, 26, 71},
      {88, 43, 29, 140, 166, 213, 37, 43, 154},
      {61, 63, 30, 155, 67, 45, 68, 1, 209},
      {142, 78, 78, 16, 255, 128, 34, 197, 171},
      {41, 40, 5, 102, 211, 183, 4, 1, 221},
      {51, 50, 17, 168, 209, 192, 23, 25, 82}
    },
    # above = 4 (B_LD_PRED)
    {
      {125, 98, 42, 88, 104, 85, 117, 175, 82},
      {95, 84, 53, 89, 128, 100, 113, 101, 45},
      {75, 79, 123, 47, 51, 128, 81, 171, 1},
      {57, 17, 5, 71, 102, 57, 53, 41, 49},
      {115, 21, 2, 10, 102, 255, 166, 23, 6},
      {38, 33, 13, 121, 57, 73, 26, 1, 85},
      {41, 10, 67, 138, 77, 110, 90, 47, 114},
      {101, 29, 16, 10, 85, 128, 101, 196, 26},
      {57, 18, 10, 102, 102, 213, 34, 20, 43},
      {117, 20, 15, 36, 163, 128, 68, 1, 26}
    },
    # above = 5 (B_RD_PRED)
    {
      {138, 31, 36, 171, 27, 166, 38, 44, 229},
      {67, 87, 58, 169, 82, 115, 26, 59, 179},
      {63, 59, 90, 180, 59, 166, 93, 73, 154},
      {40, 40, 21, 116, 143, 209, 34, 39, 175},
      {57, 46, 22, 24, 128, 1, 54, 17, 37},
      {47, 15, 16, 183, 34, 223, 49, 45, 183},
      {46, 17, 33, 183, 6, 98, 15, 32, 183},
      {65, 32, 73, 115, 28, 128, 23, 128, 205},
      {40, 3, 9, 115, 51, 192, 18, 6, 223},
      {87, 37, 9, 115, 59, 77, 64, 21, 47}
    },
    # above = 6 (B_VR_PRED)
    {
      {104, 55, 44, 218, 9, 54, 53, 130, 226},
      {64, 90, 70, 205, 40, 41, 23, 26, 57},
      {54, 57, 112, 184, 5, 41, 38, 166, 213},
      {30, 34, 26, 133, 152, 116, 10, 32, 134},
      {75, 32, 12, 51, 192, 255, 160, 43, 51},
      {39, 19, 53, 221, 26, 114, 32, 73, 255},
      {31, 9, 65, 234, 2, 15, 1, 118, 73},
      {88, 31, 35, 67, 102, 85, 55, 186, 85},
      {56, 21, 23, 111, 59, 205, 45, 37, 192},
      {55, 38, 70, 124, 73, 102, 1, 34, 98}
    },
    # above = 7 (B_VL_PRED)
    {
      {102, 61, 71, 37, 34, 53, 31, 243, 192},
      {69, 60, 71, 38, 73, 119, 28, 222, 37},
      {68, 45, 128, 34, 1, 47, 11, 245, 171},
      {62, 17, 19, 70, 146, 85, 55, 62, 70},
      {75, 15, 9, 9, 64, 255, 184, 119, 16},
      {37, 43, 37, 154, 100, 163, 85, 160, 1},
      {63, 9, 92, 136, 28, 64, 32, 201, 85},
      {86, 6, 28, 5, 64, 255, 25, 248, 1},
      {56, 8, 17, 132, 137, 255, 55, 116, 128},
      {58, 15, 20, 82, 135, 57, 26, 121, 40}
    },
    # above = 8 (B_HD_PRED)
    {
      {164, 50, 31, 137, 154, 133, 25, 35, 218},
      {51, 103, 44, 131, 131, 123, 31, 6, 158},
      {86, 40, 64, 135, 148, 224, 45, 183, 128},
      {22, 26, 17, 131, 240, 154, 14, 1, 209},
      {83, 12, 13, 54, 192, 255, 68, 47, 28},
      {45, 16, 21, 91, 64, 222, 7, 1, 197},
      {56, 21, 39, 155, 60, 138, 23, 102, 213},
      {85, 26, 85, 85, 128, 128, 32, 146, 171},
      {18, 11, 7, 63, 144, 171, 4, 4, 246},
      {35, 27, 10, 146, 174, 171, 12, 26, 128}
    },
    # above = 9 (B_HU_PRED)
    {
      {190, 80, 35, 99, 180, 80, 126, 54, 45},
      {85, 126, 47, 87, 176, 51, 41, 20, 32},
      {101, 75, 128, 139, 118, 146, 116, 128, 85},
      {56, 41, 15, 176, 236, 85, 37, 9, 62},
      {146, 36, 19, 30, 171, 255, 97, 27, 20},
      {71, 30, 17, 119, 118, 255, 17, 18, 138},
      {101, 38, 60, 138, 55, 70, 43, 26, 142},
      {138, 45, 61, 62, 219, 1, 81, 188, 64},
      {32, 41, 20, 117, 151, 142, 20, 21, 163},
      {112, 19, 12, 61, 195, 128, 48, 4, 24}
    }
  }

  # RFC 6386 §13.4 Coefficient update probabilities: [type 0..3][band 0..7][ctx 0..2][prob 0..10]
  @coeff_update_probs {
    # type 0: Y after Y2
    {
      {
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255}
      },
      {
        {176, 246, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {223, 241, 252, 255, 255, 255, 255, 255, 255, 255, 255},
        {249, 253, 253, 255, 255, 255, 255, 255, 255, 255, 255}
      },
      {
        {255, 244, 252, 255, 255, 255, 255, 255, 255, 255, 255},
        {234, 254, 254, 255, 255, 255, 255, 255, 255, 255, 255},
        {253, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255}
      },
      {
        {255, 246, 254, 255, 255, 255, 255, 255, 255, 255, 255},
        {239, 253, 254, 255, 255, 255, 255, 255, 255, 255, 255},
        {254, 255, 254, 255, 255, 255, 255, 255, 255, 255, 255}
      },
      {
        {255, 248, 254, 255, 255, 255, 255, 255, 255, 255, 255},
        {251, 255, 254, 255, 255, 255, 255, 255, 255, 255, 255},
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255}
      },
      {
        {255, 253, 254, 255, 255, 255, 255, 255, 255, 255, 255},
        {251, 254, 254, 255, 255, 255, 255, 255, 255, 255, 255},
        {254, 255, 254, 255, 255, 255, 255, 255, 255, 255, 255}
      },
      {
        {255, 254, 253, 255, 254, 255, 255, 255, 255, 255, 255},
        {250, 255, 254, 255, 254, 255, 255, 255, 255, 255, 255},
        {254, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255}
      },
      {
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255}
      }
    },
    # type 1: Y2
    {
      {
        {217, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {225, 252, 241, 253, 255, 255, 254, 255, 255, 255, 255},
        {234, 250, 241, 250, 253, 255, 253, 254, 255, 255, 255}
      },
      {
        {255, 254, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {223, 254, 254, 255, 255, 255, 255, 255, 255, 255, 255},
        {238, 253, 254, 254, 255, 255, 255, 255, 255, 255, 255}
      },
      {
        {255, 248, 254, 255, 255, 255, 255, 255, 255, 255, 255},
        {249, 254, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255}
      },
      {
        {255, 253, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {247, 254, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255}
      },
      {
        {255, 253, 254, 255, 255, 255, 255, 255, 255, 255, 255},
        {252, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255}
      },
      {
        {255, 254, 254, 255, 255, 255, 255, 255, 255, 255, 255},
        {253, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255}
      },
      {
        {255, 254, 253, 255, 255, 255, 255, 255, 255, 255, 255},
        {250, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {254, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255}
      },
      {
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255}
      }
    },
    # type 2: Chroma (U/V)
    {
      {
        {186, 251, 250, 255, 255, 255, 255, 255, 255, 255, 255},
        {234, 251, 244, 254, 255, 255, 255, 255, 255, 255, 255},
        {251, 251, 243, 253, 254, 255, 254, 255, 255, 255, 255}
      },
      {
        {255, 253, 254, 255, 255, 255, 255, 255, 255, 255, 255},
        {236, 253, 254, 255, 255, 255, 255, 255, 255, 255, 255},
        {251, 253, 253, 254, 254, 255, 255, 255, 255, 255, 255}
      },
      {
        {255, 254, 254, 255, 255, 255, 255, 255, 255, 255, 255},
        {254, 254, 254, 255, 255, 255, 255, 255, 255, 255, 255},
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255}
      },
      {
        {255, 254, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {254, 254, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {254, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255}
      },
      {
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {254, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255}
      },
      {
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255}
      },
      {
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255}
      },
      {
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255}
      }
    },
    # type 3: Y with DC (B_PRED)
    {
      {
        {248, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {250, 254, 252, 254, 255, 255, 255, 255, 255, 255, 255},
        {248, 254, 249, 253, 255, 255, 255, 255, 255, 255, 255}
      },
      {
        {255, 253, 253, 255, 255, 255, 255, 255, 255, 255, 255},
        {246, 253, 253, 255, 255, 255, 255, 255, 255, 255, 255},
        {252, 254, 251, 254, 254, 255, 255, 255, 255, 255, 255}
      },
      {
        {255, 254, 252, 255, 255, 255, 255, 255, 255, 255, 255},
        {248, 254, 253, 255, 255, 255, 255, 255, 255, 255, 255},
        {253, 255, 254, 254, 255, 255, 255, 255, 255, 255, 255}
      },
      {
        {255, 251, 254, 255, 255, 255, 255, 255, 255, 255, 255},
        {245, 251, 254, 255, 255, 255, 255, 255, 255, 255, 255},
        {253, 253, 254, 255, 255, 255, 255, 255, 255, 255, 255}
      },
      {
        {255, 251, 253, 255, 255, 255, 255, 255, 255, 255, 255},
        {252, 253, 254, 255, 255, 255, 255, 255, 255, 255, 255},
        {255, 254, 255, 255, 255, 255, 255, 255, 255, 255, 255}
      },
      {
        {255, 252, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {249, 255, 254, 255, 255, 255, 255, 255, 255, 255, 255},
        {255, 255, 254, 255, 255, 255, 255, 255, 255, 255, 255}
      },
      {
        {255, 255, 253, 255, 255, 255, 255, 255, 255, 255, 255},
        {250, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255}
      },
      {
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {254, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255},
        {255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255}
      }
    }
  }

  # RFC 6386 §13.4 Default coefficient probabilities: [type 0..3][band 0..7][ctx 0..2][prob 0..10]
  @default_coeff_probs {
    # type 0: Y after Y2
    {
      {
        {128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128},
        {128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128},
        {128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128}
      },
      {
        {253, 136, 254, 255, 228, 219, 128, 128, 128, 128, 128},
        {189, 129, 242, 255, 227, 213, 255, 219, 128, 128, 128},
        {106, 126, 227, 252, 214, 209, 255, 255, 128, 128, 128}
      },
      {
        {1, 98, 248, 255, 236, 226, 255, 255, 128, 128, 128},
        {181, 133, 238, 254, 221, 234, 255, 154, 128, 128, 128},
        {78, 134, 202, 247, 198, 180, 255, 219, 128, 128, 128}
      },
      {
        {1, 185, 249, 255, 243, 255, 128, 128, 128, 128, 128},
        {184, 150, 247, 255, 236, 224, 128, 128, 128, 128, 128},
        {77, 110, 216, 255, 236, 230, 128, 128, 128, 128, 128}
      },
      {
        {1, 101, 251, 255, 241, 255, 128, 128, 128, 128, 128},
        {170, 139, 241, 252, 236, 209, 255, 255, 128, 128, 128},
        {37, 116, 196, 243, 228, 255, 255, 255, 128, 128, 128}
      },
      {
        {1, 204, 254, 255, 245, 255, 128, 128, 128, 128, 128},
        {207, 160, 250, 255, 238, 128, 128, 128, 128, 128, 128},
        {102, 103, 231, 255, 211, 171, 128, 128, 128, 128, 128}
      },
      {
        {1, 152, 252, 255, 240, 255, 128, 128, 128, 128, 128},
        {177, 135, 243, 255, 234, 225, 128, 128, 128, 128, 128},
        {80, 129, 211, 255, 194, 224, 128, 128, 128, 128, 128}
      },
      {
        {1, 1, 255, 128, 128, 128, 128, 128, 128, 128, 128},
        {246, 1, 255, 128, 128, 128, 128, 128, 128, 128, 128},
        {255, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128}
      }
    },
    # type 1: Y2
    {
      {
        {198, 35, 237, 223, 193, 187, 162, 160, 145, 155, 62},
        {131, 45, 198, 221, 172, 176, 220, 157, 252, 221, 1},
        {68, 47, 146, 208, 149, 167, 221, 162, 255, 223, 128}
      },
      {
        {1, 149, 241, 255, 221, 224, 255, 255, 128, 128, 128},
        {184, 141, 234, 253, 222, 220, 255, 199, 128, 128, 128},
        {81, 99, 181, 242, 176, 190, 249, 202, 255, 255, 128}
      },
      {
        {1, 129, 232, 253, 214, 197, 242, 196, 255, 255, 128},
        {99, 121, 210, 250, 201, 198, 255, 202, 128, 128, 128},
        {23, 91, 163, 242, 170, 187, 247, 210, 255, 255, 128}
      },
      {
        {1, 200, 246, 255, 234, 255, 128, 128, 128, 128, 128},
        {109, 178, 241, 255, 231, 245, 255, 255, 128, 128, 128},
        {44, 130, 201, 253, 205, 192, 255, 255, 128, 128, 128}
      },
      {
        {1, 132, 239, 251, 219, 209, 255, 165, 128, 128, 128},
        {94, 136, 225, 251, 218, 190, 255, 255, 128, 128, 128},
        {22, 100, 174, 245, 186, 161, 255, 199, 128, 128, 128}
      },
      {
        {1, 182, 249, 255, 232, 235, 128, 128, 128, 128, 128},
        {124, 143, 241, 255, 227, 234, 128, 128, 128, 128, 128},
        {35, 77, 181, 251, 193, 211, 255, 205, 128, 128, 128}
      },
      {
        {1, 157, 247, 255, 236, 231, 255, 255, 128, 128, 128},
        {121, 141, 235, 255, 225, 227, 255, 255, 128, 128, 128},
        {45, 99, 188, 251, 195, 217, 255, 224, 128, 128, 128}
      },
      {
        {1, 1, 251, 255, 213, 255, 128, 128, 128, 128, 128},
        {203, 1, 248, 255, 255, 128, 128, 128, 128, 128, 128},
        {137, 1, 177, 255, 224, 255, 128, 128, 128, 128, 128}
      }
    },
    # type 2: Chroma (U/V)
    {
      {
        {253, 9, 248, 251, 207, 208, 255, 192, 128, 128, 128},
        {175, 13, 224, 243, 193, 185, 249, 198, 255, 255, 128},
        {73, 17, 171, 221, 161, 179, 236, 167, 255, 234, 128}
      },
      {
        {1, 95, 247, 253, 212, 183, 255, 255, 128, 128, 128},
        {239, 90, 244, 250, 211, 209, 255, 255, 128, 128, 128},
        {155, 77, 195, 248, 188, 195, 255, 255, 128, 128, 128}
      },
      {
        {1, 24, 239, 251, 218, 219, 255, 205, 128, 128, 128},
        {201, 51, 219, 255, 196, 186, 128, 128, 128, 128, 128},
        {69, 46, 190, 239, 201, 218, 255, 228, 128, 128, 128}
      },
      {
        {1, 191, 251, 255, 255, 128, 128, 128, 128, 128, 128},
        {223, 165, 249, 255, 213, 255, 128, 128, 128, 128, 128},
        {141, 124, 248, 255, 255, 128, 128, 128, 128, 128, 128}
      },
      {
        {1, 16, 248, 255, 255, 128, 128, 128, 128, 128, 128},
        {190, 36, 230, 255, 236, 255, 128, 128, 128, 128, 128},
        {149, 1, 255, 128, 128, 128, 128, 128, 128, 128, 128}
      },
      {
        {1, 226, 255, 128, 128, 128, 128, 128, 128, 128, 128},
        {247, 192, 255, 128, 128, 128, 128, 128, 128, 128, 128},
        {240, 128, 255, 128, 128, 128, 128, 128, 128, 128, 128}
      },
      {
        {1, 134, 252, 255, 255, 128, 128, 128, 128, 128, 128},
        {213, 62, 250, 255, 255, 128, 128, 128, 128, 128, 128},
        {55, 93, 255, 128, 128, 128, 128, 128, 128, 128, 128}
      },
      {
        {128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128},
        {128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128},
        {128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128}
      }
    },
    # type 3: Y with DC (B_PRED)
    {
      {
        {202, 24, 213, 235, 186, 191, 220, 160, 240, 175, 255},
        {126, 38, 182, 232, 169, 184, 228, 174, 255, 187, 128},
        {61, 46, 138, 219, 151, 178, 240, 170, 255, 216, 128}
      },
      {
        {1, 112, 230, 250, 199, 191, 247, 159, 255, 255, 128},
        {166, 109, 228, 252, 211, 215, 255, 174, 128, 128, 128},
        {39, 77, 162, 232, 172, 180, 245, 178, 255, 255, 128}
      },
      {
        {1, 52, 220, 246, 198, 199, 249, 220, 255, 255, 128},
        {124, 74, 191, 243, 183, 193, 250, 221, 255, 255, 128},
        {24, 71, 130, 219, 154, 170, 243, 182, 255, 255, 128}
      },
      {
        {1, 182, 225, 249, 219, 240, 255, 224, 128, 128, 128},
        {149, 150, 226, 252, 216, 205, 255, 171, 128, 128, 128},
        {28, 108, 170, 242, 183, 194, 254, 223, 255, 255, 128}
      },
      {
        {1, 81, 230, 252, 204, 203, 255, 192, 128, 128, 128},
        {123, 102, 209, 247, 188, 196, 255, 233, 128, 128, 128},
        {20, 95, 153, 243, 164, 173, 255, 203, 128, 128, 128}
      },
      {
        {1, 222, 248, 255, 216, 213, 128, 128, 128, 128, 128},
        {168, 175, 246, 252, 235, 205, 255, 255, 128, 128, 128},
        {47, 116, 215, 255, 211, 212, 255, 255, 128, 128, 128}
      },
      {
        {1, 121, 236, 253, 212, 214, 255, 255, 128, 128, 128},
        {141, 84, 213, 252, 201, 202, 255, 219, 128, 128, 128},
        {42, 80, 160, 240, 162, 185, 255, 205, 128, 128, 128}
      },
      {
        {1, 1, 255, 128, 128, 128, 128, 128, 128, 128, 128},
        {244, 1, 255, 128, 128, 128, 128, 128, 128, 128, 128},
        {238, 1, 255, 128, 128, 128, 128, 128, 128, 128, 128}
      }
    }
  }

  @doc """
  Decodes a raw VP8 keyframe payload (from a WebP `"VP8 "` chunk) into RGB pixels.
  """
  @spec decode(binary()) :: {:ok, decoded()} | {:error, error_reason()}
  def decode(data) when is_binary(data) do
    with {:ok, frame_info, part0, rest} <- parse_uncompressed_header(data),
         {:ok, hdr, part0_bd, token_bds} <- parse_compressed_header(part0, rest),
         {:ok, planes, mb_info} <- decode_macroblocks(frame_info, hdr, part0_bd, token_bds) do
      filtered = apply_loop_filter(planes, mb_info, frame_info, hdr)
      rgb_data = yuv_to_rgb(filtered, frame_info.width, frame_info.height, frame_info.mb_cols)

      {:ok,
       %{
         width: frame_info.width,
         height: frame_info.height,
         rgb_data: rgb_data,
         alpha_data: nil,
         has_alpha: false,
         color_space: :device_rgb,
         bits_per_component: 8
       }}
    end
  rescue
    _ -> {:error, :invalid_webp_lossy}
  end

  def decode(_data), do: {:error, :invalid_webp_lossy}

  # --- Uncompressed Frame Header (RFC 6386 §9.1) ---

  defp parse_uncompressed_header(
         <<tag0, tag1, tag2, 0x9D, 0x01, 0x2A, raw_w::16-little, raw_h::16-little, rest::binary>>
       ) do
    frame_tag = bor(tag0, bor(bsl(tag1, 8), bsl(tag2, 16)))
    frame_type = band(frame_tag, 1)
    first_part_size = bsr(frame_tag, 5)
    width = band(raw_w, 0x3FFF)
    height = band(raw_h, 0x3FFF)

    cond do
      frame_type != 0 ->
        {:error, :unsupported_vp8_interframe}

      width == 0 or height == 0 ->
        {:error, :invalid_webp_lossy}

      first_part_size == 0 or byte_size(rest) < first_part_size ->
        {:error, :truncated_vp8_frame}

      true ->
        <<part0::binary-size(^first_part_size), token_data::binary>> = rest

        frame_info = %{
          width: width,
          height: height,
          mb_cols: bsr(width + 15, 4),
          mb_rows: bsr(height + 15, 4)
        }

        {:ok, frame_info, part0, token_data}
    end
  end

  defp parse_uncompressed_header(<<tag0, _rest::binary>>) when band(tag0, 1) == 1 do
    {:error, :unsupported_vp8_interframe}
  end

  defp parse_uncompressed_header(_data), do: {:error, :invalid_webp_lossy}

  # --- Compressed Frame Header (RFC 6386 §9.2 - §9.10) ---

  defp parse_compressed_header(part0, token_data) do
    bd = bd_init(part0)
    {_color_space, bd} = bd_read_flag(bd)
    {_clamping_type, bd} = bd_read_flag(bd)
    {seg, bd} = parse_segmentation(bd)
    {lf, bd} = parse_loop_filter(bd)
    {log2_parts, bd} = bd_read_literal(bd, 2)
    num_parts = bsl(1, log2_parts)

    with {:ok, token_bds} <- parse_token_partitions(token_data, num_parts) do
      {quant, bd} = parse_quantization(bd)
      {_refresh_entropy, bd} = bd_read_flag(bd)
      {coeff_probs, bd} = parse_coeff_probs(bd)
      {skip_enabled, bd} = bd_read_flag(bd)

      {prob_skip_false, bd} =
        if skip_enabled == 1, do: bd_read_literal(bd, 8), else: {nil, bd}

      hdr = %{
        seg: seg,
        lf: lf,
        quant: quant,
        coeff_probs: coeff_probs,
        skip_enabled: skip_enabled == 1,
        prob_skip_false: prob_skip_false,
        num_parts: num_parts
      }

      {:ok, hdr, bd, token_bds}
    end
  end

  defp parse_segmentation(bd) do
    {enabled, bd} = bd_read_flag(bd)

    if enabled == 0 do
      {%{
         enabled: false,
         update_map: false,
         abs_mode: false,
         q: {0, 0, 0, 0},
         lf: {0, 0, 0, 0},
         probs: {255, 255, 255}
       }, bd}
    else
      parse_enabled_segmentation(bd)
    end
  end

  defp parse_enabled_segmentation(bd) do
    {update_map, bd} = bd_read_flag(bd)
    {update_data, bd} = bd_read_flag(bd)
    {abs_mode, seg_q, seg_lf, bd} = parse_seg_feature_data(bd, update_data)
    {seg_probs, bd} = parse_seg_tree_probs(bd, update_map)

    {%{
       enabled: true,
       update_map: update_map == 1,
       abs_mode: abs_mode == 1,
       q: seg_q,
       lf: seg_lf,
       probs: seg_probs
     }, bd}
  end

  defp parse_seg_feature_data(bd, 0), do: {0, {0, 0, 0, 0}, {0, 0, 0, 0}, bd}

  defp parse_seg_feature_data(bd, 1) do
    {abs_mode, bd} = bd_read_flag(bd)
    {seg_q, bd} = read_optional_signed_tuple(bd, 4, 7)
    {seg_lf, bd} = read_optional_signed_tuple(bd, 4, 6)
    {abs_mode, seg_q, seg_lf, bd}
  end

  defp parse_seg_tree_probs(bd, 0), do: {{255, 255, 255}, bd}

  defp parse_seg_tree_probs(bd, 1) do
    {list, bd} =
      Enum.map_reduce(1..3, bd, fn _, acc ->
        {present, acc} = bd_read_flag(acc)
        if present == 1, do: bd_read_literal(acc, 8), else: {255, acc}
      end)

    {List.to_tuple(list), bd}
  end

  defp parse_loop_filter(bd) do
    {filter_type, bd} = bd_read_flag(bd)
    {level, bd} = bd_read_literal(bd, 6)
    {sharpness, bd} = bd_read_literal(bd, 3)
    {delta_enabled, bd} = bd_read_flag(bd)
    {ref_deltas, mode_deltas, bd} = parse_lf_deltas(bd, delta_enabled)

    {%{
       simple: filter_type == 1,
       level: level,
       sharpness: sharpness,
       delta_enabled: delta_enabled == 1,
       ref_deltas: ref_deltas,
       mode_deltas: mode_deltas
     }, bd}
  end

  defp parse_lf_deltas(bd, 0), do: {{0, 0, 0, 0}, {0, 0, 0, 0}, bd}

  defp parse_lf_deltas(bd, 1) do
    {update, bd} = bd_read_flag(bd)

    if update == 1 do
      {ref_deltas, bd} = read_optional_signed_tuple(bd, 4, 6)
      {mode_deltas, bd} = read_optional_signed_tuple(bd, 4, 6)
      {ref_deltas, mode_deltas, bd}
    else
      {{0, 0, 0, 0}, {0, 0, 0, 0}, bd}
    end
  end

  defp parse_token_partitions(token_data, 1) do
    if byte_size(token_data) == 0 do
      {:error, :truncated_vp8_frame}
    else
      {:ok, {bd_init(token_data)}}
    end
  end

  defp parse_token_partitions(token_data, num_parts) do
    header_bytes = (num_parts - 1) * 3

    if byte_size(token_data) < header_bytes do
      {:error, :truncated_vp8_frame}
    else
      <<sizes_bin::binary-size(^header_bytes), payload::binary>> = token_data
      sizes = for <<s::24-little <- sizes_bin>>, do: s
      slice_token_partitions(payload, sizes, [])
    end
  end

  defp slice_token_partitions(payload, [], acc) do
    bds = [bd_init(payload) | acc] |> Enum.reverse() |> List.to_tuple()
    {:ok, bds}
  end

  defp slice_token_partitions(payload, [size | rest], acc) do
    if byte_size(payload) < size do
      {:error, :truncated_vp8_frame}
    else
      <<part::binary-size(^size), rem_payload::binary>> = payload
      slice_token_partitions(rem_payload, rest, [bd_init(part) | acc])
    end
  end

  defp parse_quantization(bd) do
    {y_ac_qi, bd} = bd_read_literal(bd, 7)
    {y_dc_delta, bd} = read_optional_signed(bd, 4)
    {y2_dc_delta, bd} = read_optional_signed(bd, 4)
    {y2_ac_delta, bd} = read_optional_signed(bd, 4)
    {uv_dc_delta, bd} = read_optional_signed(bd, 4)
    {uv_ac_delta, bd} = read_optional_signed(bd, 4)

    {%{
       y_ac_qi: y_ac_qi,
       y_dc_delta: y_dc_delta,
       y2_dc_delta: y2_dc_delta,
       y2_ac_delta: y2_ac_delta,
       uv_dc_delta: uv_dc_delta,
       uv_ac_delta: uv_ac_delta
     }, bd}
  end

  defp parse_coeff_probs(bd) do
    {types, bd} =
      Enum.map_reduce(0..3, bd, fn t, acc ->
        upd_t = elem(@coeff_update_probs, t)
        def_t = elem(@default_coeff_probs, t)
        parse_coeff_probs_type(acc, upd_t, def_t)
      end)

    {List.to_tuple(types), bd}
  end

  defp parse_coeff_probs_type(bd, upd_t, def_t) do
    {bands, bd} =
      Enum.map_reduce(0..7, bd, fn b, acc ->
        upd_b = elem(upd_t, b)
        def_b = elem(def_t, b)
        parse_coeff_probs_band(acc, upd_b, def_b)
      end)

    {List.to_tuple(bands), bd}
  end

  defp parse_coeff_probs_band(bd, upd_b, def_b) do
    {ctxs, bd} =
      Enum.map_reduce(0..2, bd, fn c, acc ->
        upd_c = elem(upd_b, c)
        def_c = elem(def_b, c)
        parse_coeff_probs_ctx(acc, upd_c, def_c)
      end)

    {List.to_tuple(ctxs), bd}
  end

  defp parse_coeff_probs_ctx(bd, upd_c, def_c) do
    {probs, bd} =
      Enum.map_reduce(0..10, bd, fn p, acc ->
        {update, acc} = bd_read_bool(acc, elem(upd_c, p))
        if update == 1, do: bd_read_literal(acc, 8), else: {elem(def_c, p), acc}
      end)

    {List.to_tuple(probs), bd}
  end

  defp read_optional_signed_tuple(bd, count, bits) do
    {list, bd} = Enum.map_reduce(1..count, bd, fn _, acc -> read_optional_signed(acc, bits) end)
    {List.to_tuple(list), bd}
  end

  defp read_optional_signed(bd, bits) do
    {present, bd} = bd_read_flag(bd)
    if present == 1, do: bd_read_signed(bd, bits), else: {0, bd}
  end

  # --- Macroblock Decoding Loop ---

  defp decode_macroblocks(frame_info, hdr, part0_bd, token_bds) do
    mb_cols = frame_info.mb_cols
    mb_rows = frame_info.mb_rows
    y_stride = mb_cols * 16
    uv_stride = mb_cols * 8

    state = %{
      y_plane: :array.new(y_stride * mb_rows * 16, default: 128),
      u_plane: :array.new(uv_stride * mb_rows * 8, default: 128),
      v_plane: :array.new(uv_stride * mb_rows * 8, default: 128),
      y_stride: y_stride,
      uv_stride: uv_stride,
      mb_cols: mb_cols,
      mb_rows: mb_rows,
      above_bmodes: :array.new(mb_cols * 4, default: 0),
      above_nz_y: :array.new(mb_cols * 4, default: 0),
      above_nz_y2: :array.new(mb_cols, default: 0),
      above_nz_u: :array.new(mb_cols * 2, default: 0),
      above_nz_v: :array.new(mb_cols * 2, default: 0),
      part0_bd: part0_bd,
      token_bds: token_bds,
      mb_info: :array.new(mb_cols * mb_rows, default: {0, 0, false})
    }

    final_state =
      Enum.reduce(0..(mb_rows - 1), state, fn mb_y, acc ->
        decode_mb_row(mb_y, acc, hdr)
      end)

    planes = %{
      y: final_state.y_plane,
      u: final_state.u_plane,
      v: final_state.v_plane,
      y_stride: y_stride,
      uv_stride: uv_stride
    }

    {:ok, planes, final_state.mb_info}
  end

  defp decode_mb_row(mb_y, state, hdr) do
    part_idx = rem(mb_y, hdr.num_parts)

    row_ctx = %{
      mb_y: mb_y,
      part_idx: part_idx,
      left_bmodes: {0, 0, 0, 0},
      left_nz_y: {0, 0, 0, 0},
      left_nz_y2: 0,
      left_nz_u: {0, 0},
      left_nz_v: {0, 0}
    }

    {next_state, _row_ctx} =
      Enum.reduce(0..(state.mb_cols - 1), {state, row_ctx}, fn mb_x, {st, rctx} ->
        decode_mb(mb_x, rctx, st, hdr)
      end)

    next_state
  end

  defp decode_mb(mb_x, rctx, state, hdr) do
    {mb_hdr, state, rctx} = decode_mb_header(mb_x, rctx, state, hdr)
    q = compute_mb_quantizers(mb_hdr.seg_id, hdr)
    {residuals, state, rctx} = decode_mb_residuals(mb_x, mb_hdr, q, rctx, state, hdr)
    state = reconstruct_mb(mb_x, rctx.mb_y, mb_hdr, residuals, state)

    mb_idx = rctx.mb_y * state.mb_cols + mb_x
    info = {mb_hdr.seg_id, mb_hdr.ymode, mb_hdr.skip or not residuals.any_nz}
    state = %{state | mb_info: :array.set(mb_idx, info, state.mb_info)}
    {state, rctx}
  end

  defp decode_mb_header(mb_x, rctx, state, hdr) do
    bd = state.part0_bd

    {seg_id, bd} =
      if hdr.seg.enabled and hdr.seg.update_map do
        bd_read_tree(bd, @mb_segment_tree, hdr.seg.probs)
      else
        {0, bd}
      end

    {skip, bd} =
      if hdr.skip_enabled do
        {bit, bd} = bd_read_bool(bd, hdr.prob_skip_false)
        {bit == 1, bd}
      else
        {false, bd}
      end

    {ymode, bd} = bd_read_tree(bd, @kf_ymode_tree, @kf_ymode_prob)

    {bmodes, bd, above_bmodes, left_bmodes} =
      decode_subblock_modes(ymode, mb_x, bd, state.above_bmodes, rctx.left_bmodes)

    {uv_mode, bd} = bd_read_tree(bd, @uv_mode_tree, @kf_uv_mode_prob)

    mb_hdr = %{seg_id: seg_id, skip: skip, ymode: ymode, bmodes: bmodes, uv_mode: uv_mode}
    state = %{state | part0_bd: bd, above_bmodes: above_bmodes}
    rctx = %{rctx | left_bmodes: left_bmodes}
    {mb_hdr, state, rctx}
  end

  defp decode_subblock_modes(4, mb_x, bd, above_bmodes, left_bmodes) do
    base_bx = mb_x * 4

    {bmodes_rev, bd, above_bmodes, left_bmodes} =
      Enum.reduce(0..3, {[], bd, above_bmodes, left_bmodes}, fn by,
                                                                {acc, bd_acc, ab_acc, l_acc} ->
        decode_bmode_row(by, base_bx, acc, bd_acc, ab_acc, l_acc)
      end)

    {bmodes_rev |> Enum.reverse() |> List.to_tuple(), bd, above_bmodes, left_bmodes}
  end

  defp decode_subblock_modes(ymode, mb_x, bd, above_bmodes, _left_bmodes) do
    bm = elem(@ymode_to_bmode, ymode)
    base_bx = mb_x * 4

    above_bmodes =
      above_bmodes
      |> then(&:array.set(base_bx, bm, &1))
      |> then(&:array.set(base_bx + 1, bm, &1))
      |> then(&:array.set(base_bx + 2, bm, &1))
      |> then(&:array.set(base_bx + 3, bm, &1))

    {nil, bd, above_bmodes, {bm, bm, bm, bm}}
  end

  defp decode_bmode_row(by, base_bx, acc, bd, above_bmodes, left_bmodes) do
    Enum.reduce(0..3, {acc, bd, above_bmodes, left_bmodes}, fn bx,
                                                               {b_acc, bd_acc, ab_acc, l_acc} ->
      above = :array.get(base_bx + bx, ab_acc)
      left = elem(l_acc, by)
      probs = @kf_bmode_probs |> elem(above) |> elem(left)
      {mode, bd_acc} = bd_read_tree(bd_acc, @bmode_tree, probs)
      ab_acc = :array.set(base_bx + bx, mode, ab_acc)
      l_acc = put_elem(l_acc, by, mode)
      {[mode | b_acc], bd_acc, ab_acc, l_acc}
    end)
  end

  defp compute_mb_quantizers(seg_id, hdr) do
    q =
      if hdr.seg.enabled do
        seg_val = elem(hdr.seg.q, seg_id)
        if hdr.seg.abs_mode, do: seg_val, else: hdr.quant.y_ac_qi + seg_val
      else
        hdr.quant.y_ac_qi
      end

    q = clamp(q, 0, 127)
    y2_ac_raw = div(elem(@ac_qlookup, clamp(q + hdr.quant.y2_ac_delta, 0, 127)) * 155, 100)

    %{
      y1_dc: elem(@dc_qlookup, clamp(q + hdr.quant.y_dc_delta, 0, 127)),
      y1_ac: elem(@ac_qlookup, q),
      y2_dc: elem(@dc_qlookup, clamp(q + hdr.quant.y2_dc_delta, 0, 127)) * 2,
      y2_ac: max(y2_ac_raw, 8),
      uv_dc: min(elem(@dc_qlookup, clamp(q + hdr.quant.uv_dc_delta, 0, 127)), 132),
      uv_ac: elem(@ac_qlookup, clamp(q + hdr.quant.uv_ac_delta, 0, 127))
    }
  end

  # --- Residual Token Decoding (RFC 6386 §13) ---

  defp decode_mb_residuals(mb_x, %{skip: true, ymode: ymode}, _q, rctx, state, _hdr) do
    base_y = mb_x * 4
    base_uv = mb_x * 2

    above_nz_y =
      state.above_nz_y
      |> then(&:array.set(base_y, 0, &1))
      |> then(&:array.set(base_y + 1, 0, &1))
      |> then(&:array.set(base_y + 2, 0, &1))
      |> then(&:array.set(base_y + 3, 0, &1))

    above_nz_u =
      state.above_nz_u
      |> then(&:array.set(base_uv, 0, &1))
      |> then(&:array.set(base_uv + 1, 0, &1))

    above_nz_v =
      state.above_nz_v
      |> then(&:array.set(base_uv, 0, &1))
      |> then(&:array.set(base_uv + 1, 0, &1))

    {above_nz_y2, left_nz_y2} =
      if ymode == 4 do
        {state.above_nz_y2, rctx.left_nz_y2}
      else
        {:array.set(mb_x, 0, state.above_nz_y2), 0}
      end

    state = %{
      state
      | above_nz_y: above_nz_y,
        above_nz_y2: above_nz_y2,
        above_nz_u: above_nz_u,
        above_nz_v: above_nz_v
    }

    rctx = %{
      rctx
      | left_nz_y: {0, 0, 0, 0},
        left_nz_y2: left_nz_y2,
        left_nz_u: {0, 0},
        left_nz_v: {0, 0}
    }

    {%{y: nil, u: nil, v: nil, any_nz: false}, state, rctx}
  end

  defp decode_mb_residuals(mb_x, %{skip: false, ymode: ymode}, q, rctx, state, hdr) do
    tbd = elem(state.token_bds, rctx.part_idx)
    probs = hdr.coeff_probs

    {y2_dcs, tbd, above_nz_y2, left_nz_y2, y2_nz} =
      decode_y2_block(ymode, mb_x, tbd, probs, q, state.above_nz_y2, rctx.left_nz_y2)

    {y_blocks, tbd, above_nz_y, left_nz_y, y_nz} =
      decode_y_blocks(ymode, mb_x, y2_dcs, tbd, probs, q, state.above_nz_y, rctx.left_nz_y)

    {u_blocks, tbd, above_nz_u, left_nz_u, u_nz} =
      decode_uv_blocks(mb_x, tbd, probs, q, state.above_nz_u, rctx.left_nz_u)

    {v_blocks, tbd, above_nz_v, left_nz_v, v_nz} =
      decode_uv_blocks(mb_x, tbd, probs, q, state.above_nz_v, rctx.left_nz_v)

    state = %{
      state
      | token_bds: put_elem(state.token_bds, rctx.part_idx, tbd),
        above_nz_y: above_nz_y,
        above_nz_y2: above_nz_y2,
        above_nz_u: above_nz_u,
        above_nz_v: above_nz_v
    }

    rctx = %{
      rctx
      | left_nz_y: left_nz_y,
        left_nz_y2: left_nz_y2,
        left_nz_u: left_nz_u,
        left_nz_v: left_nz_v
    }

    any_nz = y2_nz or y_nz or u_nz or v_nz
    {%{y: y_blocks, u: u_blocks, v: v_blocks, any_nz: any_nz}, state, rctx}
  end

  defp decode_y2_block(4, _mb_x, tbd, _probs, _q, above_nz_y2, left_nz_y2) do
    {nil, tbd, above_nz_y2, left_nz_y2, false}
  end

  defp decode_y2_block(_ymode, mb_x, tbd, probs, q, above_nz_y2, left_nz_y2) do
    ctx = :array.get(mb_x, above_nz_y2) + left_nz_y2
    {coeffs, nz, tbd} = decode_block_tokens(tbd, elem(probs, 1), 0, ctx, q.y2_dc, q.y2_ac)
    dcs = if nz == 1, do: iwht4x4(coeffs), else: nil
    {dcs, tbd, :array.set(mb_x, nz, above_nz_y2), nz, nz == 1}
  end

  defp decode_y_blocks(ymode, mb_x, y2_dcs, tbd, probs, q, above_nz_y, left_nz_y) do
    {type_idx, first_coeff} = if ymode == 4, do: {3, 0}, else: {0, 1}
    type_probs = elem(probs, type_idx)
    base_bx = mb_x * 4

    {blocks_rev, tbd, above_nz_y, left_nz_y, any_nz} =
      Enum.reduce(0..15, {[], tbd, above_nz_y, left_nz_y, false}, fn idx,
                                                                     {acc, bd_a, ab_a, l_a, nz_a} ->
        by = bsr(idx, 2)
        bx = band(idx, 3)
        ctx = :array.get(base_bx + bx, ab_a) + elem(l_a, by)

        {coeffs, nz, bd_a} =
          decode_block_tokens(bd_a, type_probs, first_coeff, ctx, q.y1_dc, q.y1_ac)

        dc_val = if y2_dcs != nil, do: elem(y2_dcs, idx), else: 0
        block = finalize_y_block(ymode, coeffs, nz, dc_val)
        ab_a = :array.set(base_bx + bx, nz, ab_a)
        l_a = put_elem(l_a, by, nz)
        {[block | acc], bd_a, ab_a, l_a, nz_a or nz == 1}
      end)

    {blocks_rev |> Enum.reverse() |> List.to_tuple(), tbd, above_nz_y, left_nz_y, any_nz}
  end

  defp finalize_y_block(4, coeffs, 1, _dc_val), do: idct4x4(coeffs)
  defp finalize_y_block(4, _coeffs, 0, _dc_val), do: nil

  defp finalize_y_block(_ymode, coeffs, 1, dc_val) do
    coeffs |> put_elem(0, dc_val) |> idct4x4()
  end

  defp finalize_y_block(_ymode, _coeffs, 0, 0), do: nil

  defp finalize_y_block(_ymode, _coeffs, 0, dc_val) do
    v = bsr(dc_val + 4, 3)
    {v, v, v, v, v, v, v, v, v, v, v, v, v, v, v, v}
  end

  defp decode_uv_blocks(mb_x, tbd, probs, q, above_nz, left_nz) do
    type_probs = elem(probs, 2)
    base_cx = mb_x * 2

    {blocks_rev, tbd, above_nz, left_nz, any_nz} =
      Enum.reduce(0..3, {[], tbd, above_nz, left_nz, false}, fn idx,
                                                                {acc, bd_a, ab_a, l_a, nz_a} ->
        cy = bsr(idx, 1)
        cx = band(idx, 1)
        ctx = :array.get(base_cx + cx, ab_a) + elem(l_a, cy)
        {coeffs, nz, bd_a} = decode_block_tokens(bd_a, type_probs, 0, ctx, q.uv_dc, q.uv_ac)
        block = if nz == 1, do: idct4x4(coeffs), else: nil
        ab_a = :array.set(base_cx + cx, nz, ab_a)
        l_a = put_elem(l_a, cy, nz)
        {[block | acc], bd_a, ab_a, l_a, nz_a or nz == 1}
      end)

    {blocks_rev |> Enum.reverse() |> List.to_tuple(), tbd, above_nz, left_nz, any_nz}
  end

  @zero_block {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}

  defp decode_block_tokens(bd, type_probs, first_coeff, ctx, dc_q, ac_q) do
    decode_tokens_loop(bd, type_probs, first_coeff, ctx, false, 0, @zero_block, {dc_q, ac_q})
  end

  defp decode_tokens_loop(bd, _probs, 16, _ctx, _prev_zero, has_nz, coeffs, _quants) do
    {coeffs, has_nz, bd}
  end

  defp decode_tokens_loop(bd, type_probs, i, ctx, prev_zero, has_nz, coeffs, quants) do
    band_idx = elem(@coeff_bands, i)
    p = type_probs |> elem(band_idx) |> elem(ctx)

    case check_eob(bd, p, prev_zero) do
      {:eob, bd} ->
        {coeffs, has_nz, bd}

      {:cont, bd} ->
        decode_non_eob_token(bd, type_probs, p, i, has_nz, coeffs, quants)
    end
  end

  defp check_eob(bd, _p, true), do: {:cont, bd}

  defp check_eob(bd, p, false) do
    {not_eob, bd} = bd_read_bool(bd, elem(p, 0))
    if not_eob == 0, do: {:eob, bd}, else: {:cont, bd}
  end

  defp decode_non_eob_token(bd, type_probs, p, i, has_nz, coeffs, {dc_q, ac_q} = quants) do
    {non_zero, bd} = bd_read_bool(bd, elem(p, 1))

    if non_zero == 0 do
      decode_tokens_loop(bd, type_probs, i + 1, 0, true, has_nz, coeffs, quants)
    else
      {mag, next_ctx, bd} = decode_coeff_magnitude(bd, p)
      {sign, bd} = bd_read_flag(bd)
      signed = if sign == 1, do: -mag, else: mag
      q = if i == 0, do: dc_q, else: ac_q
      pos = elem(@zigzag, i)
      coeffs = put_elem(coeffs, pos, signed * q)
      decode_tokens_loop(bd, type_probs, i + 1, next_ctx, false, 1, coeffs, quants)
    end
  end

  defp decode_coeff_magnitude(bd, p) do
    {gt1, bd} = bd_read_bool(bd, elem(p, 2))

    if gt1 == 0 do
      {1, 1, bd}
    else
      {mag, bd} = decode_gt1_magnitude(bd, p)
      {mag, 2, bd}
    end
  end

  defp decode_gt1_magnitude(bd, p) do
    {gt4, bd} = bd_read_bool(bd, elem(p, 3))

    if gt4 == 0 do
      decode_2_to_4(bd, p)
    else
      decode_category_magnitude(bd, p)
    end
  end

  defp decode_2_to_4(bd, p) do
    {gt2, bd} = bd_read_bool(bd, elem(p, 4))

    if gt2 == 0 do
      {2, bd}
    else
      {is4, bd} = bd_read_bool(bd, elem(p, 5))
      {3 + is4, bd}
    end
  end

  defp decode_category_magnitude(bd, p) do
    {ge11, bd} = bd_read_bool(bd, elem(p, 6))

    if ge11 == 0 do
      {cat2, bd} = bd_read_bool(bd, elem(p, 7))
      if cat2 == 0, do: read_cat_extra(bd, 5, @pcat1), else: read_cat_extra(bd, 7, @pcat2)
    else
      decode_cat3_to_6(bd, p)
    end
  end

  defp decode_cat3_to_6(bd, p) do
    {ge35, bd} = bd_read_bool(bd, elem(p, 8))

    if ge35 == 0 do
      {cat4, bd} = bd_read_bool(bd, elem(p, 9))
      if cat4 == 0, do: read_cat_extra(bd, 11, @pcat3), else: read_cat_extra(bd, 19, @pcat4)
    else
      {cat6, bd} = bd_read_bool(bd, elem(p, 10))
      if cat6 == 0, do: read_cat_extra(bd, 35, @pcat5), else: read_cat_extra(bd, 67, @pcat6)
    end
  end

  defp read_cat_extra(bd, base, probs) do
    {extra, bd} =
      Enum.reduce(probs, {0, bd}, fn prob, {acc, bd_acc} ->
        {bit, bd_acc} = bd_read_bool(bd_acc, prob)
        {bor(bsl(acc, 1), bit), bd_acc}
      end)

    {base + extra, bd}
  end

  # --- Inverse WHT & Exact Integer Inverse DCT (RFC 6386 §14.3 & §14.4) ---

  defp iwht4x4(c) do
    {v0, v4, v8, v12} = iwht_col(elem(c, 0), elem(c, 4), elem(c, 8), elem(c, 12))
    {v1, v5, v9, v13} = iwht_col(elem(c, 1), elem(c, 5), elem(c, 9), elem(c, 13))
    {v2, v6, v10, v14} = iwht_col(elem(c, 2), elem(c, 6), elem(c, 10), elem(c, 14))
    {v3, v7, v11, v15} = iwht_col(elem(c, 3), elem(c, 7), elem(c, 11), elem(c, 15))

    {o0, o1, o2, o3} = iwht_row(v0, v1, v2, v3)
    {o4, o5, o6, o7} = iwht_row(v4, v5, v6, v7)
    {o8, o9, o10, o11} = iwht_row(v8, v9, v10, v11)
    {o12, o13, o14, o15} = iwht_row(v12, v13, v14, v15)

    {o0, o1, o2, o3, o4, o5, o6, o7, o8, o9, o10, o11, o12, o13, o14, o15}
  end

  defp iwht_col(c0, c1, c2, c3) do
    a1 = c0 + c3
    b1 = c1 + c2
    c1_ = c1 - c2
    d1 = c0 - c3
    {a1 + b1, c1_ + d1, a1 - b1, d1 - c1_}
  end

  defp iwht_row(r0, r1, r2, r3) do
    a1 = r0 + r3
    b1 = r1 + r2
    c1 = r1 - r2
    d1 = r0 - r3
    {bsr(a1 + b1 + 3, 3), bsr(c1 + d1 + 3, 3), bsr(a1 - b1 + 3, 3), bsr(d1 - c1 + 3, 3)}
  end

  defp idct4x4(c) do
    {v0, v4, v8, v12} = idct_col(elem(c, 0), elem(c, 4), elem(c, 8), elem(c, 12))
    {v1, v5, v9, v13} = idct_col(elem(c, 1), elem(c, 5), elem(c, 9), elem(c, 13))
    {v2, v6, v10, v14} = idct_col(elem(c, 2), elem(c, 6), elem(c, 10), elem(c, 14))
    {v3, v7, v11, v15} = idct_col(elem(c, 3), elem(c, 7), elem(c, 11), elem(c, 15))

    {o0, o1, o2, o3} = idct_row(v0, v1, v2, v3)
    {o4, o5, o6, o7} = idct_row(v4, v5, v6, v7)
    {o8, o9, o10, o11} = idct_row(v8, v9, v10, v11)
    {o12, o13, o14, o15} = idct_row(v12, v13, v14, v15)

    {o0, o1, o2, o3, o4, o5, o6, o7, o8, o9, o10, o11, o12, o13, o14, o15}
  end

  defp idct_col(c0, c1, c2, c3) do
    a1 = c0 + c2
    b1 = c0 - c2
    t1 = bsr(c1 * @sinpi8sqrt2, 16)
    t2 = c3 + bsr(c3 * @cospi8sqrt2minus1, 16)
    c1_ = t1 - t2
    t3 = c1 + bsr(c1 * @cospi8sqrt2minus1, 16)
    t4 = bsr(c3 * @sinpi8sqrt2, 16)
    d1 = t3 + t4
    {a1 + d1, b1 + c1_, b1 - c1_, a1 - d1}
  end

  defp idct_row(r0, r1, r2, r3) do
    a1 = r0 + r2
    b1 = r0 - r2
    t1 = bsr(r1 * @sinpi8sqrt2, 16)
    t2 = r3 + bsr(r3 * @cospi8sqrt2minus1, 16)
    c1 = t1 - t2
    t3 = r1 + bsr(r1 * @cospi8sqrt2minus1, 16)
    t4 = bsr(r3 * @sinpi8sqrt2, 16)
    d1 = t3 + t4
    {bsr(a1 + d1 + 4, 3), bsr(b1 + c1 + 4, 3), bsr(b1 - c1 + 4, 3), bsr(a1 - d1 + 4, 3)}
  end

  # --- Intra Prediction & Reconstruction (RFC 6386 §12) ---

  defp reconstruct_mb(mb_x, mb_y, mb_hdr, residuals, state) do
    y_plane =
      reconstruct_luma(
        state.y_plane,
        state.y_stride,
        mb_x,
        mb_y,
        state.mb_cols,
        mb_hdr.ymode,
        mb_hdr.bmodes,
        residuals.y
      )

    u_plane =
      reconstruct_chroma(state.u_plane, state.uv_stride, mb_x, mb_y, mb_hdr.uv_mode, residuals.u)

    v_plane =
      reconstruct_chroma(state.v_plane, state.uv_stride, mb_x, mb_y, mb_hdr.uv_mode, residuals.v)

    %{state | y_plane: y_plane, u_plane: u_plane, v_plane: v_plane}
  end

  defp reconstruct_luma(plane, stride, mb_x, mb_y, mb_cols, 4, bmodes, y_res) do
    x0 = mb_x * 16
    y0 = mb_y * 16
    mb_above_right = load_mb_above_right(plane, stride, x0, y0, mb_x, mb_cols)

    Enum.reduce(0..15, plane, fn idx, pl ->
      by = bsr(idx, 2)
      bx = band(idx, 3)
      sx = x0 + bx * 4
      sy = y0 + by * 4
      mode = elem(bmodes, idx)
      res = if y_res != nil, do: elem(y_res, idx), else: nil
      {a, l, tl} = load_4x4_neighbors(pl, stride, sx, sy, bx, by, mb_above_right)
      pred = predict_4x4(mode, a, l, tl)
      write_4x4_block(pl, stride, sx, sy, pred, res)
    end)
  end

  defp reconstruct_luma(plane, stride, mb_x, mb_y, _mb_cols, ymode, _bmodes, y_res) do
    x0 = mb_x * 16
    y0 = mb_y * 16
    plane = predict_16x16(plane, stride, x0, y0, mb_x, mb_y, ymode)
    add_residuals_grid(plane, stride, x0, y0, 4, y_res)
  end

  defp reconstruct_chroma(plane, stride, mb_x, mb_y, uv_mode, uv_res) do
    x0 = mb_x * 8
    y0 = mb_y * 8
    plane = predict_8x8(plane, stride, x0, y0, mb_x, mb_y, uv_mode)
    add_residuals_grid(plane, stride, x0, y0, 2, uv_res)
  end

  defp add_residuals_grid(plane, _stride, _x0, _y0, _n, nil), do: plane

  defp add_residuals_grid(plane, stride, x0, y0, n, blocks) do
    Enum.reduce(0..(n * n - 1), plane, fn idx, pl ->
      case elem(blocks, idx) do
        nil ->
          pl

        res ->
          bx = rem(idx, n) * 4
          by = div(idx, n) * 4
          add_residual_4x4(pl, stride, x0 + bx, y0 + by, res)
      end
    end)
  end

  defp add_residual_4x4(plane, stride, sx, sy, res) do
    Enum.reduce(0..3, plane, fn r, pl ->
      row_off = (sy + r) * stride + sx
      r4 = r * 4

      pl
      |> add_pixel_clamped(row_off, elem(res, r4))
      |> add_pixel_clamped(row_off + 1, elem(res, r4 + 1))
      |> add_pixel_clamped(row_off + 2, elem(res, r4 + 2))
      |> add_pixel_clamped(row_off + 3, elem(res, r4 + 3))
    end)
  end

  defp add_pixel_clamped(plane, idx, delta) do
    :array.set(idx, clamp255(:array.get(idx, plane) + delta), plane)
  end

  defp write_4x4_block(plane, stride, sx, sy, pred, nil) do
    Enum.reduce(0..3, plane, fn r, pl ->
      row_off = (sy + r) * stride + sx
      r4 = r * 4

      pl
      |> then(&:array.set(row_off, elem(pred, r4), &1))
      |> then(&:array.set(row_off + 1, elem(pred, r4 + 1), &1))
      |> then(&:array.set(row_off + 2, elem(pred, r4 + 2), &1))
      |> then(&:array.set(row_off + 3, elem(pred, r4 + 3), &1))
    end)
  end

  defp write_4x4_block(plane, stride, sx, sy, pred, res) do
    Enum.reduce(0..3, plane, fn r, pl ->
      row_off = (sy + r) * stride + sx
      r4 = r * 4

      pl
      |> then(&:array.set(row_off, clamp255(elem(pred, r4) + elem(res, r4)), &1))
      |> then(&:array.set(row_off + 1, clamp255(elem(pred, r4 + 1) + elem(res, r4 + 1)), &1))
      |> then(&:array.set(row_off + 2, clamp255(elem(pred, r4 + 2) + elem(res, r4 + 2)), &1))
      |> then(&:array.set(row_off + 3, clamp255(elem(pred, r4 + 3) + elem(res, r4 + 3)), &1))
    end)
  end

  # --- 16x16 & 8x8 Intra Prediction ---

  defp predict_16x16(plane, stride, x0, y0, mb_x, mb_y, mode) do
    predict_square(plane, stride, {x0, y0}, {mb_x, mb_y}, {16, 4}, mode)
  end

  defp predict_8x8(plane, stride, x0, y0, mb_x, mb_y, mode) do
    predict_square(plane, stride, {x0, y0}, {mb_x, mb_y}, {8, 3}, mode)
  end

  defp predict_square(plane, stride, {x0, y0}, {mb_x, mb_y}, {size, shift}, 0) do
    dc = compute_dc(plane, stride, x0, y0, mb_x, mb_y, size, shift)
    fill_square(plane, stride, x0, y0, size, dc)
  end

  defp predict_square(plane, stride, {x0, y0}, {_mb_x, mb_y}, {size, _shift}, 1) do
    above = load_above_line(plane, stride, x0, y0, mb_y, size)

    Enum.reduce(0..(size - 1), plane, fn r, pl ->
      row_off = (y0 + r) * stride + x0
      Enum.reduce(0..(size - 1), pl, fn c, p -> :array.set(row_off + c, elem(above, c), p) end)
    end)
  end

  defp predict_square(plane, stride, {x0, y0}, {mb_x, _mb_y}, {size, _shift}, 2) do
    left = load_left_line(plane, stride, x0, y0, mb_x, size)

    Enum.reduce(0..(size - 1), plane, fn r, pl ->
      lv = elem(left, r)
      row_off = (y0 + r) * stride + x0
      Enum.reduce(0..(size - 1), pl, fn c, p -> :array.set(row_off + c, lv, p) end)
    end)
  end

  defp predict_square(plane, stride, {x0, y0}, {mb_x, mb_y}, {size, _shift}, 3) do
    above = load_above_line(plane, stride, x0, y0, mb_y, size)
    left = load_left_line(plane, stride, x0, y0, mb_x, size)
    tl = load_tl_pixel(plane, stride, x0, y0, mb_x, mb_y)

    Enum.reduce(0..(size - 1), plane, fn r, pl ->
      lv = elem(left, r) - tl
      row_off = (y0 + r) * stride + x0

      Enum.reduce(0..(size - 1), pl, fn c, p ->
        :array.set(row_off + c, clamp255(lv + elem(above, c)), p)
      end)
    end)
  end

  defp compute_dc(_plane, _stride, _x0, _y0, 0, 0, _size, _shift), do: 128

  defp compute_dc(plane, stride, x0, y0, mb_x, mb_y, size, shift) do
    sum_a = if mb_y > 0, do: sum_row(plane, (y0 - 1) * stride + x0, size), else: 0
    sum_l = if mb_x > 0, do: sum_col(plane, y0 * stride + x0 - 1, stride, size), else: 0

    cond do
      mb_x > 0 and mb_y > 0 -> bsr(sum_a + sum_l + size, shift + 1)
      mb_y > 0 -> bsr(sum_a + bsr(size, 1), shift)
      true -> bsr(sum_l + bsr(size, 1), shift)
    end
  end

  defp sum_row(plane, start, size) do
    Enum.reduce(0..(size - 1), 0, fn i, acc -> acc + :array.get(start + i, plane) end)
  end

  defp sum_col(plane, start, stride, size) do
    Enum.reduce(0..(size - 1), 0, fn i, acc -> acc + :array.get(start + i * stride, plane) end)
  end

  defp fill_square(plane, stride, x0, y0, size, val) do
    Enum.reduce(0..(size - 1), plane, fn r, pl ->
      row_off = (y0 + r) * stride + x0
      Enum.reduce(0..(size - 1), pl, fn c, p -> :array.set(row_off + c, val, p) end)
    end)
  end

  defp load_above_line(_plane, _stride, _x0, _y0, 0, size) do
    List.duplicate(127, size) |> List.to_tuple()
  end

  defp load_above_line(plane, stride, x0, y0, _mb_y, size) do
    off = (y0 - 1) * stride + x0
    Enum.map(0..(size - 1), &:array.get(off + &1, plane)) |> List.to_tuple()
  end

  defp load_left_line(_plane, _stride, _x0, _y0, 0, size) do
    List.duplicate(129, size) |> List.to_tuple()
  end

  defp load_left_line(plane, stride, x0, y0, _mb_x, size) do
    Enum.map(0..(size - 1), &:array.get((y0 + &1) * stride + x0 - 1, plane)) |> List.to_tuple()
  end

  defp load_tl_pixel(_plane, _stride, _x0, _y0, _mb_x, 0), do: 127
  defp load_tl_pixel(_plane, _stride, _x0, _y0, 0, _mb_y), do: 129

  defp load_tl_pixel(plane, stride, x0, y0, _mb_x, _mb_y),
    do: :array.get((y0 - 1) * stride + x0 - 1, plane)

  # --- 4x4 B_PRED Neighbors & All 10 Modes (RFC 6386 §12.3) ---

  defp load_mb_above_right(_plane, _stride, _x0, 0, _mb_x, _mb_cols), do: {127, 127, 127, 127}

  defp load_mb_above_right(plane, stride, x0, y0, mb_x, mb_cols) do
    row_off = (y0 - 1) * stride

    if mb_x + 1 < mb_cols do
      {
        :array.get(row_off + x0 + 16, plane),
        :array.get(row_off + x0 + 17, plane),
        :array.get(row_off + x0 + 18, plane),
        :array.get(row_off + x0 + 19, plane)
      }
    else
      edge = :array.get(row_off + x0 + 15, plane)
      {edge, edge, edge, edge}
    end
  end

  defp load_4x4_neighbors(plane, stride, sx, sy, bx, _by, mb_above_right) do
    {a0, a1, a2, a3} =
      if sy == 0 do
        {127, 127, 127, 127}
      else
        off = (sy - 1) * stride + sx

        {:array.get(off, plane), :array.get(off + 1, plane), :array.get(off + 2, plane),
         :array.get(off + 3, plane)}
      end

    {a4, a5, a6, a7} =
      cond do
        sy == 0 ->
          {127, 127, 127, 127}

        bx == 3 ->
          mb_above_right

        true ->
          off = (sy - 1) * stride + sx + 4

          {:array.get(off, plane), :array.get(off + 1, plane), :array.get(off + 2, plane),
           :array.get(off + 3, plane)}
      end

    {l0, l1, l2, l3} =
      if sx == 0 do
        {129, 129, 129, 129}
      else
        {
          :array.get(sy * stride + sx - 1, plane),
          :array.get((sy + 1) * stride + sx - 1, plane),
          :array.get((sy + 2) * stride + sx - 1, plane),
          :array.get((sy + 3) * stride + sx - 1, plane)
        }
      end

    tl =
      cond do
        sy == 0 -> 127
        sx == 0 -> 129
        true -> :array.get((sy - 1) * stride + sx - 1, plane)
      end

    {{a0, a1, a2, a3, a4, a5, a6, a7}, {l0, l1, l2, l3}, tl}
  end

  # Mode 0: B_DC_PRED
  defp predict_4x4(0, {a0, a1, a2, a3, _, _, _, _}, {l0, l1, l2, l3}, _tl) do
    v = bsr(a0 + a1 + a2 + a3 + l0 + l1 + l2 + l3 + 4, 3)
    {v, v, v, v, v, v, v, v, v, v, v, v, v, v, v, v}
  end

  # Mode 1: B_TM_PRED
  defp predict_4x4(1, {a0, a1, a2, a3, _, _, _, _}, {l0, l1, l2, l3}, tl) do
    {
      clamp255(l0 + a0 - tl),
      clamp255(l0 + a1 - tl),
      clamp255(l0 + a2 - tl),
      clamp255(l0 + a3 - tl),
      clamp255(l1 + a0 - tl),
      clamp255(l1 + a1 - tl),
      clamp255(l1 + a2 - tl),
      clamp255(l1 + a3 - tl),
      clamp255(l2 + a0 - tl),
      clamp255(l2 + a1 - tl),
      clamp255(l2 + a2 - tl),
      clamp255(l2 + a3 - tl),
      clamp255(l3 + a0 - tl),
      clamp255(l3 + a1 - tl),
      clamp255(l3 + a2 - tl),
      clamp255(l3 + a3 - tl)
    }
  end

  # Mode 2: B_VE_PRED
  defp predict_4x4(2, {a0, a1, a2, a3, a4, _, _, _}, _l, tl) do
    v0 = avg3(tl, a0, a1)
    v1 = avg3(a0, a1, a2)
    v2 = avg3(a1, a2, a3)
    v3 = avg3(a2, a3, a4)
    {v0, v1, v2, v3, v0, v1, v2, v3, v0, v1, v2, v3, v0, v1, v2, v3}
  end

  # Mode 3: B_HE_PRED
  defp predict_4x4(3, _a, {l0, l1, l2, l3}, tl) do
    r0 = avg3(tl, l0, l1)
    r1 = avg3(l0, l1, l2)
    r2 = avg3(l1, l2, l3)
    r3 = avg3(l2, l3, l3)
    {r0, r0, r0, r0, r1, r1, r1, r1, r2, r2, r2, r2, r3, r3, r3, r3}
  end

  # Mode 4: B_LD_PRED
  defp predict_4x4(4, {a0, a1, a2, a3, a4, a5, a6, a7}, _l, _tl) do
    p0 = avg3(a0, a1, a2)
    p1 = avg3(a1, a2, a3)
    p2 = avg3(a2, a3, a4)
    p3 = avg3(a3, a4, a5)
    p4 = avg3(a4, a5, a6)
    p5 = avg3(a5, a6, a7)
    p6 = avg3(a6, a7, a7)
    {p0, p1, p2, p3, p1, p2, p3, p4, p2, p3, p4, p5, p3, p4, p5, p6}
  end

  # Mode 5: B_RD_PRED
  defp predict_4x4(5, {a0, a1, a2, a3, _, _, _, _}, {l0, l1, l2, l3}, tl) do
    p0 = avg3(l3, l2, l1)
    p1 = avg3(l2, l1, l0)
    p2 = avg3(l1, l0, tl)
    p3 = avg3(l0, tl, a0)
    p4 = avg3(tl, a0, a1)
    p5 = avg3(a0, a1, a2)
    p6 = avg3(a1, a2, a3)
    {p3, p4, p5, p6, p2, p3, p4, p5, p1, p2, p3, p4, p0, p1, p2, p3}
  end

  # Mode 6: B_VR_PRED
  defp predict_4x4(6, {a0, a1, a2, a3, _, _, _, _}, {l0, l1, l2, _l3}, tl) do
    e0 = avg2(tl, a0)
    e1 = avg2(a0, a1)
    e2 = avg2(a1, a2)
    e3 = avg2(a2, a3)
    o0 = avg3(l0, tl, a0)
    o1 = avg3(tl, a0, a1)
    o2 = avg3(a0, a1, a2)
    o3 = avg3(a1, a2, a3)
    l_1 = avg3(l1, l0, tl)
    l_2 = avg3(l2, l1, l0)
    {e0, e1, e2, e3, o0, o1, o2, o3, l_1, e0, e1, e2, l_2, o0, o1, o2}
  end

  # Mode 7: B_VL_PRED
  defp predict_4x4(7, {a0, a1, a2, a3, a4, a5, a6, a7}, _l, _tl) do
    e0 = avg2(a0, a1)
    e1 = avg2(a1, a2)
    e2 = avg2(a2, a3)
    e3 = avg2(a3, a4)
    o0 = avg3(a0, a1, a2)
    o1 = avg3(a1, a2, a3)
    o2 = avg3(a2, a3, a4)
    o3 = avg3(a3, a4, a5)
    o4 = avg3(a4, a5, a6)
    o5 = avg3(a5, a6, a7)
    {e0, e1, e2, e3, o0, o1, o2, o3, e1, e2, e3, o4, o1, o2, o3, o5}
  end

  # Mode 8: B_HD_PRED
  defp predict_4x4(8, {a0, a1, a2, _a3, _, _, _, _}, {l0, l1, l2, l3}, tl) do
    r00 = avg2(tl, l0)
    r01 = avg3(l0, tl, a0)
    r02 = avg3(tl, a0, a1)
    r03 = avg3(a0, a1, a2)
    r10 = avg2(l0, l1)
    r11 = avg3(l1, l0, tl)
    r20 = avg2(l1, l2)
    r21 = avg3(l2, l1, l0)
    r30 = avg2(l2, l3)
    r31 = avg3(l3, l2, l1)
    {r00, r01, r02, r03, r10, r11, r00, r01, r20, r21, r10, r11, r30, r31, r20, r21}
  end

  # Mode 9: B_HU_PRED
  defp predict_4x4(9, _a, {l0, l1, l2, l3}, _tl) do
    p0 = avg2(l0, l1)
    p1 = avg3(l0, l1, l2)
    p2 = avg2(l1, l2)
    p3 = avg3(l1, l2, l3)
    p4 = avg2(l2, l3)
    p5 = avg3(l2, l3, l3)
    {p0, p1, p2, p3, p2, p3, p4, p5, p4, p5, l3, l3, l3, l3, l3, l3}
  end

  defp avg2(a, b), do: bsr(a + b + 1, 1)
  defp avg3(a, b, c), do: bsr(a + 2 * b + c + 2, 2)

  # --- Loop Filter (RFC 6386 §15) ---

  defp apply_loop_filter(planes, _mb_info, _frame_info, %{lf: %{level: 0}}), do: planes

  defp apply_loop_filter(planes, mb_info, frame_info, hdr) do
    Enum.reduce(0..(frame_info.mb_rows - 1), planes, fn mb_y, pl ->
      Enum.reduce(0..(frame_info.mb_cols - 1), pl, fn mb_x, pl_acc ->
        mb_idx = mb_y * frame_info.mb_cols + mb_x
        {seg_id, ymode, skip_all} = :array.get(mb_idx, mb_info)
        filter_mb(pl_acc, mb_x, mb_y, seg_id, ymode, skip_all, hdr)
      end)
    end)
  end

  defp filter_mb(planes, mb_x, mb_y, seg_id, ymode, skip_all, hdr) do
    lvl = compute_mb_lf_level(seg_id, ymode, hdr)

    if lvl <= 0 do
      planes
    else
      params = compute_lf_params(lvl, hdr.lf.sharpness)
      filter_sub = not skip_all or ymode == 4

      if hdr.lf.simple do
        filter_mb_simple(planes, mb_x, mb_y, filter_sub, params)
      else
        filter_mb_normal(planes, mb_x, mb_y, filter_sub, params)
      end
    end
  end

  defp compute_mb_lf_level(seg_id, ymode, hdr) do
    base =
      if hdr.seg.enabled do
        seg_val = elem(hdr.seg.lf, seg_id)
        if hdr.seg.abs_mode, do: seg_val, else: hdr.lf.level + seg_val
      else
        hdr.lf.level
      end

    lvl = clamp(base, 0, 63)

    if hdr.lf.delta_enabled do
      delta =
        elem(hdr.lf.ref_deltas, 0) + if(ymode == 4, do: elem(hdr.lf.mode_deltas, 0), else: 0)

      clamp(lvl + delta, 0, 63)
    else
      lvl
    end
  end

  defp compute_lf_params(lvl, sharpness) do
    interior =
      if sharpness > 0 do
        shifted = bsr(lvl, if(sharpness > 4, do: 2, else: 1))
        min(shifted, 9 - sharpness)
      else
        lvl
      end

    interior = max(interior, 1)

    hev =
      cond do
        lvl >= 40 -> 2
        lvl >= 15 -> 1
        true -> 0
      end

    %{
      interior: interior,
      mb_limit: 2 * (lvl + 2) + interior,
      sub_limit: 2 * lvl + interior,
      hev: hev
    }
  end

  defp filter_mb_simple(planes, mb_x, mb_y, filter_sub, params) do
    x0 = mb_x * 16
    y0 = mb_y * 16
    s = planes.y_stride
    y = planes.y

    y = if mb_x > 0, do: simple_v_edge(y, s, x0, y0, params.mb_limit), else: y
    y = if filter_sub, do: simple_v_sub(y, s, x0, y0, params.sub_limit), else: y
    y = if mb_y > 0, do: simple_h_edge(y, s, x0, y0, params.mb_limit), else: y
    y = if filter_sub, do: simple_h_sub(y, s, x0, y0, params.sub_limit), else: y

    %{planes | y: y}
  end

  defp simple_v_sub(y, s, x0, y0, lim) do
    y
    |> simple_v_edge(s, x0 + 4, y0, lim)
    |> simple_v_edge(s, x0 + 8, y0, lim)
    |> simple_v_edge(s, x0 + 12, y0, lim)
  end

  defp simple_h_sub(y, s, x0, y0, lim) do
    y
    |> simple_h_edge(s, x0, y0 + 4, lim)
    |> simple_h_edge(s, x0, y0 + 8, lim)
    |> simple_h_edge(s, x0, y0 + 12, lim)
  end

  defp simple_v_edge(plane, stride, x, y0, limit) do
    Enum.reduce(0..15, plane, fn dy, pl ->
      idx = (y0 + dy) * stride + x
      simple_filter_4(pl, idx - 2, idx - 1, idx, idx + 1, limit)
    end)
  end

  defp simple_h_edge(plane, stride, x0, y, limit) do
    Enum.reduce(0..15, plane, fn dx, pl ->
      idx = y * stride + x0 + dx
      simple_filter_4(pl, idx - 2 * stride, idx - stride, idx, idx + stride, limit)
    end)
  end

  defp simple_filter_4(pl, i_p1, i_p0, i_q0, i_q1, limit) do
    p1 = :array.get(i_p1, pl)
    p0 = :array.get(i_p0, pl)
    q0 = :array.get(i_q0, pl)
    q1 = :array.get(i_q1, pl)

    if abs(p0 - q0) * 2 + bsr(abs(p1 - q1), 1) <= limit do
      w = clamp_s8(3 * (q0 - p0) + clamp_s8(p1 - q1))
      a1 = bsr(clamp_s8(w + 4), 3)
      a2 = bsr(clamp_s8(w + 3), 3)

      pl
      |> then(&:array.set(i_p0, clamp255(p0 + a2), &1))
      |> then(&:array.set(i_q0, clamp255(q0 - a1), &1))
    else
      pl
    end
  end

  defp filter_mb_normal(planes, mb_x, mb_y, filter_sub, params) do
    x0 = mb_x * 16
    y0 = mb_y * 16
    cx0 = mb_x * 8
    cy0 = mb_y * 8
    mb_pos = {mb_x, mb_y}

    y = filter_plane_normal(planes.y, planes.y_stride, {x0, y0}, 16, mb_pos, filter_sub, params)
    u = filter_plane_normal(planes.u, planes.uv_stride, {cx0, cy0}, 8, mb_pos, filter_sub, params)
    v = filter_plane_normal(planes.v, planes.uv_stride, {cx0, cy0}, 8, mb_pos, filter_sub, params)

    %{planes | y: y, u: u, v: v}
  end

  defp filter_plane_normal(pl, stride, {x0, y0}, size, {mb_x, mb_y}, filter_sub, params) do
    pl = if mb_x > 0, do: normal_v_edge(pl, stride, x0, y0, size, true, params), else: pl
    pl = if filter_sub, do: normal_v_sub(pl, stride, x0, y0, size, params), else: pl
    pl = if mb_y > 0, do: normal_h_edge(pl, stride, x0, y0, size, true, params), else: pl
    if filter_sub, do: normal_h_sub(pl, stride, x0, y0, size, params), else: pl
  end

  defp normal_v_sub(pl, s, x0, y0, 16, params) do
    pl
    |> normal_v_edge(s, x0 + 4, y0, 16, false, params)
    |> normal_v_edge(s, x0 + 8, y0, 16, false, params)
    |> normal_v_edge(s, x0 + 12, y0, 16, false, params)
  end

  defp normal_v_sub(pl, s, x0, y0, 8, params),
    do: normal_v_edge(pl, s, x0 + 4, y0, 8, false, params)

  defp normal_h_sub(pl, s, x0, y0, 16, params) do
    pl
    |> normal_h_edge(s, x0, y0 + 4, 16, false, params)
    |> normal_h_edge(s, x0, y0 + 8, 16, false, params)
    |> normal_h_edge(s, x0, y0 + 12, 16, false, params)
  end

  defp normal_h_sub(pl, s, x0, y0, 8, params),
    do: normal_h_edge(pl, s, x0, y0 + 4, 8, false, params)

  defp normal_v_edge(pl, stride, x, y0, size, is_mb, params) do
    Enum.reduce(0..(size - 1), pl, fn dy, acc ->
      idx = (y0 + dy) * stride + x
      normal_filter_line(acc, idx, 1, is_mb, params)
    end)
  end

  defp normal_h_edge(pl, stride, x0, y, size, is_mb, params) do
    Enum.reduce(0..(size - 1), pl, fn dx, acc ->
      idx = y * stride + x0 + dx
      normal_filter_line(acc, idx, stride, is_mb, params)
    end)
  end

  defp normal_filter_line(pl, idx, step, is_mb, params) do
    taps = {
      :array.get(idx - 4 * step, pl),
      :array.get(idx - 3 * step, pl),
      :array.get(idx - 2 * step, pl),
      :array.get(idx - step, pl),
      :array.get(idx, pl),
      :array.get(idx + step, pl),
      :array.get(idx + 2 * step, pl),
      :array.get(idx + 3 * step, pl)
    }

    edge_limit = if is_mb, do: params.mb_limit, else: params.sub_limit

    if normal_filter_mask?(taps, edge_limit, params.interior) do
      {_p3, p2, p1, p0, q0, q1, q2, _q3} = taps
      hev = abs(p1 - p0) > params.hev or abs(q1 - q0) > params.hev
      apply_normal_taps(pl, idx, step, is_mb, hev, {p2, p1, p0, q0, q1, q2})
    else
      pl
    end
  end

  defp normal_filter_mask?({p3, p2, p1, p0, q0, q1, q2, q3}, edge_limit, ilim) do
    abs(p0 - q0) * 2 + bsr(abs(p1 - q1), 1) <= edge_limit and
      max_interior_diff(p3, p2, p1, p0) <= ilim and
      max_interior_diff(q3, q2, q1, q0) <= ilim
  end

  defp max_interior_diff(a, b, c, d) do
    max(abs(a - b), max(abs(b - c), abs(c - d)))
  end

  defp apply_normal_taps(pl, idx, step, true, false, {p2, p1, p0, q0, q1, q2}) do
    w = clamp_s8(3 * (q0 - p0) + clamp_s8(p1 - q1))
    a1 = bsr(27 * w + 63, 7)
    a2 = bsr(18 * w + 63, 7)
    a3 = bsr(9 * w + 63, 7)

    pl
    |> then(&:array.set(idx - 3 * step, clamp255(p2 + a3), &1))
    |> then(&:array.set(idx - 2 * step, clamp255(p1 + a2), &1))
    |> then(&:array.set(idx - step, clamp255(p0 + a1), &1))
    |> then(&:array.set(idx, clamp255(q0 - a1), &1))
    |> then(&:array.set(idx + step, clamp255(q1 - a2), &1))
    |> then(&:array.set(idx + 2 * step, clamp255(q2 - a3), &1))
  end

  defp apply_normal_taps(pl, idx, step, _is_mb, hev, {_p2, p1, p0, q0, q1, _q2}) do
    w0 = if hev, do: clamp_s8(p1 - q1), else: 0
    w = clamp_s8(3 * (q0 - p0) + w0)
    a1 = bsr(clamp_s8(w + 4), 3)
    a2 = bsr(clamp_s8(w + 3), 3)

    pl =
      pl
      |> then(&:array.set(idx - step, clamp255(p0 + a2), &1))
      |> then(&:array.set(idx, clamp255(q0 - a1), &1))

    if hev do
      pl
    else
      a3 = bsr(a1 + 1, 1)

      pl
      |> then(&:array.set(idx - 2 * step, clamp255(p1 + a3), &1))
      |> then(&:array.set(idx + step, clamp255(q1 - a3), &1))
    end
  end

  # --- YUV 4:2:0 -> RGB 8-bit (BT.601) ---

  defp yuv_to_rgb(planes, width, height, mb_cols) do
    y_stride = mb_cols * 16
    uv_stride = mb_cols * 8
    y_arr = planes.y
    u_arr = planes.u
    v_arr = planes.v

    for py <- 0..(height - 1), px <- 0..(width - 1), into: <<>> do
      y_val = :array.get(py * y_stride + px, y_arr)
      uv_idx = bsr(py, 1) * uv_stride + bsr(px, 1)
      u_val = :array.get(uv_idx, u_arr)
      v_val = :array.get(uv_idx, v_arr)

      c = y_val - 16
      d = u_val - 128
      e = v_val - 128

      r = clamp255(bsr(298 * c + 409 * e + 128, 8))
      g = clamp255(bsr(298 * c - 100 * d - 208 * e + 128, 8))
      b = clamp255(bsr(298 * c + 516 * d + 128, 8))
      <<r, g, b>>
    end
  end

  # --- Boolean Arithmetic Decoder (RFC 6386 §7.3) ---

  defp bd_init(<<b0, b1, rest::binary>>), do: {rest, bor(bsl(b0, 8), b1), 255, 0}
  defp bd_init(<<b0>>), do: {<<>>, bsl(b0, 8), 255, 0}
  defp bd_init(<<>>), do: {<<>>, 0, 255, 0}

  defp bd_read_bool({bin, value, range, count}, prob) do
    split = 1 + bsr((range - 1) * prob, 8)
    big_split = bsl(split, 8)

    if value >= big_split do
      {1, bd_renorm(bin, value - big_split, range - split, count)}
    else
      {0, bd_renorm(bin, value, split, count)}
    end
  end

  defp bd_renorm(bin, value, range, count) when range < 128 do
    next_val = bsl(value, 1)
    next_range = bsl(range, 1)
    next_count = count + 1

    if next_count == 8 do
      case bin do
        <<byte, rest::binary>> -> bd_renorm(rest, bor(next_val, byte), next_range, 0)
        <<>> -> bd_renorm(<<>>, next_val, next_range, 0)
      end
    else
      bd_renorm(bin, next_val, next_range, next_count)
    end
  end

  defp bd_renorm(bin, value, range, count), do: {bin, value, range, count}

  defp bd_read_flag(bd), do: bd_read_bool(bd, 128)

  defp bd_read_literal(bd, n), do: bd_read_literal_loop(bd, n, 0)

  defp bd_read_literal_loop(bd, 0, acc), do: {acc, bd}

  defp bd_read_literal_loop(bd, n, acc) do
    {bit, bd} = bd_read_flag(bd)
    bd_read_literal_loop(bd, n - 1, bor(bsl(acc, 1), bit))
  end

  defp bd_read_signed(bd, n) do
    {mag, bd} = bd_read_literal(bd, n)
    {sign, bd} = bd_read_flag(bd)
    {if(sign == 1, do: -mag, else: mag), bd}
  end

  defp bd_read_tree(bd, tree, probs), do: bd_read_tree_loop(bd, tree, probs, 0)

  defp bd_read_tree_loop(bd, tree, probs, idx) do
    {bit, bd} = bd_read_bool(bd, elem(probs, bsr(idx, 1)))
    next = elem(tree, idx + bit)
    if next <= 0, do: {-next, bd}, else: bd_read_tree_loop(bd, tree, probs, next)
  end

  # --- Math Helpers ---

  defp clamp(v, lo, _hi) when v < lo, do: lo
  defp clamp(v, _lo, hi) when v > hi, do: hi
  defp clamp(v, _lo, _hi), do: v

  defp clamp255(v) when v < 0, do: 0
  defp clamp255(v) when v > 255, do: 255
  defp clamp255(v), do: v

  defp clamp_s8(v) when v < -128, do: -128
  defp clamp_s8(v) when v > 127, do: 127
  defp clamp_s8(v), do: v

  # --- Minimal Spec-Compliant VP8 Keyframe Encoder Helper (for tests) ---

  @doc false
  @spec encode_vp8_solid(pos_integer(), pos_integer(), {0..255, 0..255, 0..255}) :: binary()
  def encode_vp8_solid(width, height, {r, g, b}) do
    {y, u, v} = rgb_to_yuv(r, g, b)
    encode_vp8_blocks(width, height, fn _mb_x, _mb_y -> {y, u, v} end)
  end

  @doc false
  @spec encode_vp8_blocks(
          pos_integer(),
          pos_integer(),
          (non_neg_integer(), non_neg_integer() -> {0..255, 0..255, 0..255})
        ) :: binary()
  def encode_vp8_blocks(width, height, mb_yuv_fn)
      when is_integer(width) and width > 0 and is_integer(height) and height > 0 and
             is_function(mb_yuv_fn, 2) do
    mb_cols = bsr(width + 15, 4)
    mb_rows = bsr(height + 15, 4)

    p0 = encode_part0_header(be_init())
    p0 = encode_part0_mbs(p0, mb_cols, mb_rows)
    part0 = be_finish(p0)

    part1 = encode_token_partition(mb_cols, mb_rows, mb_yuv_fn)

    frame_tag = bor(bsl(byte_size(part0), 5), bsl(1, 4))

    vp8_payload =
      <<band(frame_tag, 0xFF), band(bsr(frame_tag, 8), 0xFF), band(bsr(frame_tag, 16), 0xFF),
        0x9D, 0x01, 0x2A, width::16-little, height::16-little, part0::binary, part1::binary>>

    pad = if rem(byte_size(vp8_payload), 2) == 1, do: <<0>>, else: <<>>
    chunk = <<"VP8 ", byte_size(vp8_payload)::32-little, vp8_payload::binary, pad::binary>>
    <<"RIFF", 4 + byte_size(chunk)::32-little, "WEBP", chunk::binary>>
  end

  defp encode_part0_header(be) do
    # color_space=0, clamping=0, seg=0, lf_type=0, lf_level=0, sharpness=0, lf_delta=0,
    # log2_parts=0, y_ac_qi=0 (dc_q=4, y2_dc_q=8, uv_dc_q=4), 5 delta flags=0, refresh=0
    be =
      be
      |> be_write_literal(0, 1)
      |> be_write_literal(0, 1)
      |> be_write_literal(0, 1)
      |> be_write_literal(0, 1)
      |> be_write_literal(0, 6)
      |> be_write_literal(0, 3)
      |> be_write_literal(0, 1)
      |> be_write_literal(0, 2)
      |> be_write_literal(0, 7)
      |> be_write_literal(0, 5)
      |> be_write_literal(0, 1)

    # 1056 coeff prob update flags = 0, followed by mb_no_skip_coeff = 0
    be
    |> encode_zero_coeff_updates()
    |> be_write_literal(0, 1)
  end

  defp encode_zero_coeff_updates(be) do
    probs =
      for t <- 0..3, b <- 0..7, c <- 0..2, p <- 0..10 do
        @coeff_update_probs |> elem(t) |> elem(b) |> elem(c) |> elem(p)
      end

    Enum.reduce(probs, be, fn prob, acc -> be_write_bool(acc, 0, prob) end)
  end

  defp encode_part0_mbs(be, mb_cols, mb_rows) do
    Enum.reduce(1..(mb_cols * mb_rows), be, fn _, acc ->
      # ymode = DC_PRED (0): tree {-4, 2, 4, 6, 0, -1, -2, -3} -> bits 1, 0, 0 with probs 145, 156, 163
      # uv_mode = DC_PRED (0): tree {0, 2, -1, 4, -2, -3} -> bit 0 with prob 142
      acc
      |> be_write_bool(1, elem(@kf_ymode_prob, 0))
      |> be_write_bool(0, elem(@kf_ymode_prob, 1))
      |> be_write_bool(0, elem(@kf_ymode_prob, 2))
      |> be_write_bool(0, elem(@kf_uv_mode_prob, 0))
    end)
  end

  defp encode_token_partition(mb_cols, mb_rows, mb_yuv_fn) do
    init = %{
      be: be_init(),
      above_y: :array.new(mb_cols, default: 128),
      above_u: :array.new(mb_cols, default: 128),
      above_v: :array.new(mb_cols, default: 128),
      above_nz_y2: :array.new(mb_cols, default: 0),
      above_nz_u: :array.new(mb_cols * 2, default: 0),
      above_nz_v: :array.new(mb_cols * 2, default: 0)
    }

    final =
      Enum.reduce(0..(mb_rows - 1), init, fn mb_y, st ->
        encode_token_row(mb_y, mb_cols, mb_yuv_fn, st)
      end)

    be_finish(final.be)
  end

  defp encode_token_row(mb_y, mb_cols, mb_yuv_fn, st) do
    {st, _left} =
      Enum.reduce(0..(mb_cols - 1), {st, {128, 128, 128, 0, {0, 0}, {0, 0}}}, fn mb_x,
                                                                                 {s, left} ->
        encode_token_mb(mb_x, mb_y, mb_yuv_fn.(mb_x, mb_y), s, left)
      end)

    st
  end

  defp encode_token_mb(mb_x, mb_y, {ty, tu, tv}, st, {ly, lu, lv, l_y2, l_u, l_v}) do
    pred_y = dc_pred_const(mb_x, mb_y, :array.get(mb_x, st.above_y), ly)
    pred_u = dc_pred_const(mb_x, mb_y, :array.get(mb_x, st.above_u), lu)
    pred_v = dc_pred_const(mb_x, mb_y, :array.get(mb_x, st.above_v), lv)

    # With y_ac_qi=0: y2_dc_q=8 -> iwht(dc*8) gives (dc*8+3)>>3 = dc -> idct gives (dc+4)>>3
    # So to get residual delta = ty - pred_y, we need y2_dc_coeff = round((ty - pred_y) * 8) / 8?
    # Exact: y2_dc_coeff = (ty - pred_y) * 8, dequant = coeff * 8 = delta * 64,
    # iwht(64*delta) = (64*delta + 3) >> 3 = 8*delta, idct_dc(8*delta) = (8*delta + 4) >> 3 = delta!
    y2_coeff = (ty - pred_y) * 8
    y2_ctx = :array.get(mb_x, st.above_nz_y2) + l_y2
    {be, y2_nz} = encode_dc_only_block(st.be, elem(@default_coeff_probs, 1), y2_ctx, y2_coeff)

    # 16 Y blocks (type 0, start at coeff 1): all EOB with ctx 0
    y_prob0 = @default_coeff_probs |> elem(0) |> elem(1) |> elem(0) |> elem(0)
    be = Enum.reduce(1..16, be, fn _, acc -> be_write_bool(acc, 0, y_prob0) end)

    # For U & V (uv_dc_q = 4): idct_dc(coeff * 4) = (4 * coeff + 4) >> 3 = (coeff + 1) >> 1
    # So coeff = (target - pred) * 2 gives exact delta!
    u_coeff = (tu - pred_u) * 2
    v_coeff = (tv - pred_v) * 2
    {be, above_nz_u, next_l_u} = encode_4_uv_dc(be, mb_x, u_coeff, st.above_nz_u, l_u)
    {be, above_nz_v, next_l_v} = encode_4_uv_dc(be, mb_x, v_coeff, st.above_nz_v, l_v)

    rec_y = clamp255(pred_y + (ty - pred_y))
    rec_u = clamp255(pred_u + bsr(u_coeff * 4 + 4, 3))
    rec_v = clamp255(pred_v + bsr(v_coeff * 4 + 4, 3))

    next_st = %{
      st
      | be: be,
        above_y: :array.set(mb_x, rec_y, st.above_y),
        above_u: :array.set(mb_x, rec_u, st.above_u),
        above_v: :array.set(mb_x, rec_v, st.above_v),
        above_nz_y2: :array.set(mb_x, y2_nz, st.above_nz_y2),
        above_nz_u: above_nz_u,
        above_nz_v: above_nz_v
    }

    {next_st, {rec_y, rec_u, rec_v, y2_nz, next_l_u, next_l_v}}
  end

  defp dc_pred_const(0, 0, _a, _l), do: 128
  defp dc_pred_const(0, _mb_y, a, _l), do: a
  defp dc_pred_const(_mb_x, 0, _a, l), do: l
  defp dc_pred_const(_mb_x, _mb_y, a, l), do: bsr(a + l + 1, 1)

  defp encode_4_uv_dc(be, mb_x, coeff, above_nz, left_nz) do
    base = mb_x * 2
    uv_probs = elem(@default_coeff_probs, 2)

    Enum.reduce(0..3, {be, above_nz, left_nz}, fn idx, {b_acc, ab_acc, l_acc} ->
      cy = bsr(idx, 1)
      cx = band(idx, 1)
      ctx = :array.get(base + cx, ab_acc) + elem(l_acc, cy)
      {b_acc, nz} = encode_dc_only_block(b_acc, uv_probs, ctx, coeff)
      {b_acc, :array.set(base + cx, nz, ab_acc), put_elem(l_acc, cy, nz)}
    end)
  end

  defp encode_dc_only_block(be, type_probs, ctx, 0) do
    p0 = type_probs |> elem(0) |> elem(ctx) |> elem(0)
    {be_write_bool(be, 0, p0), 0}
  end

  defp encode_dc_only_block(be, type_probs, ctx, coeff) do
    p = type_probs |> elem(0) |> elem(ctx)
    mag = abs(coeff)
    sign = if coeff < 0, do: 1, else: 0

    be = be |> be_write_bool(1, elem(p, 0)) |> be_write_bool(1, elem(p, 1))
    {be, next_ctx} = encode_coeff_mag(be, p, mag)
    be = be_write_bool(be, sign, 128)
    # EOB at index 1 (band 1)
    p_eob = type_probs |> elem(1) |> elem(next_ctx) |> elem(0)
    {be_write_bool(be, 0, p_eob), 1}
  end

  defp encode_coeff_mag(be, p, 1), do: {be_write_bool(be, 0, elem(p, 2)), 1}

  defp encode_coeff_mag(be, p, mag) do
    be = be_write_bool(be, 1, elem(p, 2))
    {encode_gt1_mag(be, p, mag), 2}
  end

  defp encode_gt1_mag(be, p, 2),
    do: be |> be_write_bool(0, elem(p, 3)) |> be_write_bool(0, elem(p, 4))

  defp encode_gt1_mag(be, p, mag) when mag in 3..4 do
    be
    |> be_write_bool(0, elem(p, 3))
    |> be_write_bool(1, elem(p, 4))
    |> be_write_bool(mag - 3, elem(p, 5))
  end

  defp encode_gt1_mag(be, p, mag) when mag in 5..6 do
    be
    |> be_write_bool(1, elem(p, 3))
    |> be_write_bool(0, elem(p, 6))
    |> be_write_bool(0, elem(p, 7))
    |> write_cat_extra(mag - 5, @pcat1)
  end

  defp encode_gt1_mag(be, p, mag) when mag in 7..10 do
    be
    |> be_write_bool(1, elem(p, 3))
    |> be_write_bool(0, elem(p, 6))
    |> be_write_bool(1, elem(p, 7))
    |> write_cat_extra(mag - 7, @pcat2)
  end

  defp encode_gt1_mag(be, p, mag) when mag in 11..18 do
    be
    |> be_write_bool(1, elem(p, 3))
    |> be_write_bool(1, elem(p, 6))
    |> be_write_bool(0, elem(p, 8))
    |> be_write_bool(0, elem(p, 9))
    |> write_cat_extra(mag - 11, @pcat3)
  end

  defp encode_gt1_mag(be, p, mag) when mag in 19..34 do
    be
    |> be_write_bool(1, elem(p, 3))
    |> be_write_bool(1, elem(p, 6))
    |> be_write_bool(0, elem(p, 8))
    |> be_write_bool(1, elem(p, 9))
    |> write_cat_extra(mag - 19, @pcat4)
  end

  defp encode_gt1_mag(be, p, mag) when mag in 35..66 do
    be
    |> be_write_bool(1, elem(p, 3))
    |> be_write_bool(1, elem(p, 6))
    |> be_write_bool(1, elem(p, 8))
    |> be_write_bool(0, elem(p, 10))
    |> write_cat_extra(mag - 35, @pcat5)
  end

  defp encode_gt1_mag(be, p, mag) do
    be
    |> be_write_bool(1, elem(p, 3))
    |> be_write_bool(1, elem(p, 6))
    |> be_write_bool(1, elem(p, 8))
    |> be_write_bool(1, elem(p, 10))
    |> write_cat_extra(mag - 67, @pcat6)
  end

  defp write_cat_extra(be, extra, probs) do
    nbits = length(probs)

    probs
    |> Enum.with_index()
    |> Enum.reduce(be, fn {prob, idx}, acc ->
      bit = band(bsr(extra, nbits - 1 - idx), 1)
      be_write_bool(acc, bit, prob)
    end)
  end

  defp rgb_to_yuv(r, g, b) do
    y = clamp255(bsr(66 * r + 129 * g + 25 * b + 128, 8) + 16)
    u = clamp255(bsr(-38 * r - 74 * g + 112 * b + 128, 8) + 128)
    v = clamp255(bsr(112 * r - 94 * g - 18 * b + 128, 8) + 128)
    {y, u, v}
  end

  # --- Boolean Arithmetic Encoder (RFC 6386 §7.2) ---

  defp be_init, do: {[], 0, 255, -24}

  defp be_write_bool({out, low, range, bit_cnt}, bit, prob) do
    split = 1 + bsr((range - 1) * prob, 8)

    {low, range} =
      if bit == 1 do
        {low + split, range - split}
      else
        {low, split}
      end

    be_renorm(out, low, range, bit_cnt)
  end

  defp be_renorm(out, low, range, bit_cnt) when range < 128 do
    range = bsl(range, 1)
    low = bsl(low, 1)
    bit_cnt = bit_cnt + 1

    if bit_cnt == 0 do
      out = if bsr(low, 32) > 0, do: be_carry(out), else: out
      byte = band(bsr(low, 24), 0xFF)
      be_renorm([byte | out], band(low, 0x00FFFFFF), range, -8)
    else
      be_renorm(out, low, range, bit_cnt)
    end
  end

  defp be_renorm(out, low, range, bit_cnt), do: {out, low, range, bit_cnt}

  defp be_carry([255 | rest]), do: [0 | be_carry(rest)]
  defp be_carry([b | rest]), do: [b + 1 | rest]
  defp be_carry([]), do: [1]

  defp be_write_literal(be, val, n) do
    Enum.reduce((n - 1)..0//-1, be, fn shift, acc ->
      be_write_bool(acc, band(bsr(val, shift), 1), 128)
    end)
  end

  defp be_finish(be) do
    {out, _low, _range, _cnt} =
      Enum.reduce(1..32, be, fn _, acc -> be_write_bool(acc, 0, 128) end)

    out |> Enum.reverse() |> IO.iodata_to_binary()
  end
end
