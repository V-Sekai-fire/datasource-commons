#include "slang-cpp-prelude.h"

#ifdef SLANG_PRELUDE_NAMESPACE
using namespace SLANG_PRELUDE_NAMESPACE;
#endif

#line 2086 "../runtime/kanren_search.slang"
struct GlobalParams_0 {
	RWStructuredBuffer<int32_t> W_0;
	RWStructuredBuffer<int32_t> H_0;
	RWStructuredBuffer<int32_t> R_0;
	RWStructuredBuffer<int32_t> S_0;
	RWStructuredBuffer<int32_t> C_0;
	RWStructuredBuffer<int32_t> EV_0;
	RWStructuredBuffer<int32_t> K_0;
	RWStructuredBuffer<int32_t> KV_0;
	RWStructuredBuffer<int32_t> MP_0;
	RWStructuredBuffer<int32_t> OC_0;
	RWStructuredBuffer<int32_t> B_0;
	RWStructuredBuffer<int32_t> RS_0;
	RWStructuredBuffer<int32_t> CP_0;
	RWStructuredBuffer<int32_t> TR_0;
};

#line 2086
struct KernelContext_0 {
	GlobalParams_0 *globalParams_0;
};

#line 30
static void die_0(int32_t code_0, KernelContext_0 *kernelContext_0) {
#line 31
	if ((*(&(kernelContext_0->globalParams_0->R_0)[int(1)])) == int(0)) {
#line 32
		*(&(kernelContext_0->globalParams_0->R_0)[int(1)]) = code_0;

#line 31
	}

	return;
}

#line 36
static int32_t alloc_0(int32_t n_0, KernelContext_0 *kernelContext_1) {
#line 37
	int32_t *_S1 = (&(kernelContext_1->globalParams_0->R_0)[int(0)]);

#line 37
	int32_t t_0 = *_S1;
	int32_t _S2 = *_S1 + n_0;

#line 38
	if (_S2 > (*(&(kernelContext_1->globalParams_0->R_0)[int(15)]))) {
#line 38
		die_0(int(1), kernelContext_1);

		return int(64);
	}
	*(&(kernelContext_1->globalParams_0->R_0)[int(0)]) = _S2;
	return t_0;
}

static int32_t mk_0(int32_t tag_0, KernelContext_0 *kernelContext_2) {
#line 46
	int32_t _S3 = alloc_0(int(4), kernelContext_2);

	*(&(kernelContext_2->globalParams_0->H_0)[_S3]) = tag_0;
	*(&(kernelContext_2->globalParams_0->H_0)[_S3 + int(1)]) = int(0);
	return _S3;
}

#line 247
static int32_t konst_new_0(int32_t i_0, KernelContext_0 *kernelContext_3) {
#line 248
	int32_t k_0 = int(5) + int(3) * *(&(kernelContext_3->globalParams_0->W_0)[int(1)]) + int(3) * i_0;
	int32_t *_S4 = (&(kernelContext_3->globalParams_0->W_0)[k_0]);

#line 249
	int32_t kind_0 = *_S4;

#line 249
	int32_t t_1;

	if ((*_S4) == int(1)) {
#line 251
		int32_t _S5 = mk_0(int(2), kernelContext_3);

		*(&(kernelContext_3->globalParams_0->H_0)[_S5 + int(2)]) = *(&(kernelContext_3->globalParams_0->W_0)[k_0 + int(1)]);
		*(&(kernelContext_3->globalParams_0->H_0)[_S5 + int(3)]) = *(&(kernelContext_3->globalParams_0->W_0)[k_0 + int(2)]);

#line 254
		t_1 = _S5;

#line 251
	} else {
		if (kind_0 == int(2)) {
#line 256
			int32_t _S6 = mk_0(int(3), kernelContext_3);

			*(&(kernelContext_3->globalParams_0->H_0)[_S6 + int(2)]) = *(&(kernelContext_3->globalParams_0->W_0)[k_0 + int(1)]);
			*(&(kernelContext_3->globalParams_0->H_0)[_S6 + int(3)]) = *(&(kernelContext_3->globalParams_0->W_0)[k_0 + int(2)]);

#line 259
			t_1 = _S6;

#line 256
		} else {
			if (kind_0 == int(3)) {
#line 261
				int32_t _S7 = mk_0(int(4), kernelContext_3);

				int32_t *_S8 = (&(kernelContext_3->globalParams_0->H_0)[_S7 + int(1)]);

#line 263
				if ((*(&(kernelContext_3->globalParams_0->W_0)[k_0 + int(1)])) != int(0)) {
#line 263
					t_1 = int(1);

#line 263
				} else {
#line 263
					t_1 = int(0);

#line 263
				}

#line 263
				*_S8 = t_1;

#line 263
				t_1 = _S7;

#line 261
			} else {
#line 261
				int32_t _S9 = mk_0(int(5), kernelContext_3);

#line 266
				*(&(kernelContext_3->globalParams_0->H_0)[_S9 + int(1)]) = *(&(kernelContext_3->globalParams_0->W_0)[k_0 + int(1)]);

#line 266
				t_1 = _S9;

#line 261
			}

#line 256
		}

#line 251
	}

#line 270
	return t_1;
}

#line 74
static void reroot_0(int32_t v0_0, KernelContext_0 *kernelContext_4) {
#line 74
	bool _S10;
	if ((*(&(kernelContext_4->globalParams_0->H_0)[v0_0])) == int(1)) {
#line 76
		return;
	}

#line 76
	int32_t x_0 = v0_0;

#line 76
	int32_t sp_0 = int(0);

	for (;;) {
#line 80
		if ((*(&(kernelContext_4->globalParams_0->H_0)[x_0])) == int(2)) {
#line 80
			_S10 = (*(&(kernelContext_4->globalParams_0->R_0)[int(1)])) == int(0);

#line 80
		} else {
#line 80
			_S10 = false;

#line 80
		}

#line 80
		if (_S10) {
		} else {
#line 80
			break;
		}

#line 81
		if (sp_0 > (*(&(kernelContext_4->globalParams_0->R_0)[int(23)]) - int(1))) {
#line 81
			die_0(int(1), kernelContext_4);

			return;
		}
		*(&(kernelContext_4->globalParams_0->RS_0)[sp_0]) = x_0;
		int32_t _S11 = sp_0 + int(1);

#line 86
		x_0 = *(&(kernelContext_4->globalParams_0->H_0)[x_0 + int(3)]);

#line 86
		sp_0 = _S11;

#line 80
	}

#line 89
	for (;;) {
#line 89
		if (sp_0 > int(0)) {
#line 89
			_S10 = (*(&(kernelContext_4->globalParams_0->R_0)[int(1)])) == int(0);

#line 89
		} else {
#line 89
			_S10 = false;

#line 89
		}

#line 89
		if (_S10) {
		} else {
#line 89
			break;
		}

#line 90
		int32_t sp_1 = sp_0 - int(1);
		int32_t *_S12 = (&(kernelContext_4->globalParams_0->RS_0)[sp_1]);

#line 91
		int32_t d_0 = *_S12;
		int32_t r_0 = *(&(kernelContext_4->globalParams_0->H_0)[*_S12 + int(3)]);
		int32_t *_S13 = (&(kernelContext_4->globalParams_0->H_0)[*_S12 + int(1)]);

#line 93
		int32_t i_1 = *_S13;
		int32_t old_0 = *(&(kernelContext_4->globalParams_0->B_0)[*_S13]);
		*(&(kernelContext_4->globalParams_0->B_0)[*_S13]) = *(&(kernelContext_4->globalParams_0->H_0)[*_S12 + int(2)]);
		*(&(kernelContext_4->globalParams_0->H_0)[r_0]) = int(2);
		*(&(kernelContext_4->globalParams_0->H_0)[r_0 + int(1)]) = i_1;
		*(&(kernelContext_4->globalParams_0->H_0)[r_0 + int(2)]) = old_0;
		*(&(kernelContext_4->globalParams_0->H_0)[r_0 + int(3)]) = d_0;
		*(&(kernelContext_4->globalParams_0->H_0)[d_0]) = int(1);

#line 100
		sp_0 = sp_1;

#line 89
	}

#line 102
	return;
}

#line 1560
static int32_t push_0(int32_t pc_0, int32_t fr_0, int32_t next_0, KernelContext_0 *kernelContext_5) {
#line 1560
	int32_t _S14 = alloc_0(int(3), kernelContext_5);

	*(&(kernelContext_5->globalParams_0->H_0)[_S14]) = pc_0;
	*(&(kernelContext_5->globalParams_0->H_0)[_S14 + int(1)]) = fr_0;
	*(&(kernelContext_5->globalParams_0->H_0)[_S14 + int(2)]) = next_0;
	return _S14;
}

#line 273
static int32_t konst_0(int32_t i_2, KernelContext_0 *kernelContext_6) {
#line 274
	return *(&(kernelContext_6->globalParams_0->H_0)[*(&(kernelContext_6->globalParams_0->R_0)[int(34)]) + i_2]);
}

static int32_t inst_0(int32_t *pc_1, int32_t frame_0, KernelContext_0 *kernelContext_7) {
	*(&(kernelContext_7->globalParams_0->S_0)[int(0)]) = int(8);

#line 279
	int32_t sp_2 = int(1);
	for (;;) {
#line 280
		bool _S15;

#line 280
		if (sp_2 > int(0)) {
#line 280
			_S15 = (*(&(kernelContext_7->globalParams_0->R_0)[int(1)])) == int(0);

#line 280
		} else {
#line 280
			_S15 = false;

#line 280
		}

#line 280
		if (_S15) {
		} else {
#line 280
			break;
		}

#line 281
		int32_t sp_3 = sp_2 - int(1);
		int32_t hole_0 = *(&(kernelContext_7->globalParams_0->S_0)[sp_3]);
		int32_t k_1 = *(&(kernelContext_7->globalParams_0->W_0)[*pc_1]);
		*pc_1 = *pc_1 + int(1);

#line 284
		int32_t t_2;

#line 284
		int32_t sp_4;

		if (k_1 == int(1)) {
#line 287
			int32_t _S16 = *(&(kernelContext_7->globalParams_0->H_0)[frame_0 + *(&(kernelContext_7->globalParams_0->W_0)[*pc_1])]);
			*pc_1 = *pc_1 + int(1);

#line 288
			t_2 = _S16;

#line 288
			sp_4 = sp_3;

#line 286
		} else {
			if (k_1 == int(2)) {
#line 290
				int32_t _S17 = konst_0(*(&(kernelContext_7->globalParams_0->W_0)[*pc_1]), kernelContext_7);

				*pc_1 = *pc_1 + int(1);

#line 292
				t_2 = _S17;

#line 292
				sp_4 = sp_3;

#line 290
			} else {
				if (k_1 == int(4)) {
#line 294
					t_2 = int(16);

#line 294
					sp_4 = sp_3;

#line 294
				} else {
					int32_t _S18 = sp_3 + int(2);

#line 297
					if (_S18 > (*(&(kernelContext_7->globalParams_0->R_0)[int(16)]))) {
#line 297
						die_0(int(1), kernelContext_7);

						return int(16);
					}

#line 299
					int32_t _S19 = mk_0(int(7), kernelContext_7);

					*(&(kernelContext_7->globalParams_0->S_0)[sp_3]) = _S19 + int(3);
					*(&(kernelContext_7->globalParams_0->S_0)[sp_3 + int(1)]) = _S19 + int(2);

#line 303
					t_2 = _S19;

#line 303
					sp_4 = _S18;

#line 294
				}

#line 290
			}

#line 286
		}

#line 308
		*(&(kernelContext_7->globalParams_0->H_0)[hole_0]) = t_2;

#line 308
		sp_2 = sp_4;

#line 280
	}

#line 310
	return *(&(kernelContext_7->globalParams_0->H_0)[int(8)]);
}

#line 104
static int32_t walk_0(int32_t t0_0, int32_t s_0, KernelContext_0 *kernelContext_8) {
#line 105
	if (s_0 != int(0)) {
#line 105
		reroot_0(s_0, kernelContext_8);

#line 105
	}

#line 105
	int32_t t_3 = t0_0;

	for (;;) {
#line 109
		bool _S20;

#line 109
		if ((*(&(kernelContext_8->globalParams_0->H_0)[t_3])) == int(1)) {
#line 109
			_S20 = (*(&(kernelContext_8->globalParams_0->R_0)[int(1)])) == int(0);

#line 109
		} else {
#line 109
			_S20 = false;

#line 109
		}

#line 109
		if (_S20) {
		} else {
#line 109
			break;
		}

#line 109
		bool _S21;
		if (s_0 == int(0)) {
#line 110
			_S21 = (*(&(kernelContext_8->globalParams_0->R_0)[int(24)])) == int(0);

#line 110
		} else {
#line 110
			_S21 = false;

#line 110
		}

#line 110
		if (_S21) {
#line 111
			return t_3;
		}
		int32_t *_S22 = (&(kernelContext_8->globalParams_0->H_0)[t_3 + int(1)]);

#line 113
		int32_t id_0 = *_S22;

#line 113
		bool _S23;
		if ((*_S22) < int(0)) {
#line 114
			_S23 = true;

#line 114
		} else {
#line 114
			_S23 = id_0 > (*(&(kernelContext_8->globalParams_0->R_0)[int(22)]) - int(1));

#line 114
		}

#line 114
		if (_S23) {
#line 115
			return t_3;
		}
		int32_t *_S24 = (&(kernelContext_8->globalParams_0->B_0)[id_0]);

#line 117
		int32_t b_0 = *_S24;
		if ((*_S24) == int(0)) {
#line 119
			return t_3;
		}

#line 119
		t_3 = b_0;

#line 109
	}

#line 123
	return t_3;
}

#line 156
static int32_t occurs_0(int32_t vid_0, int32_t t0_1, int32_t s_1, KernelContext_0 *kernelContext_9) {
	*(&(kernelContext_9->globalParams_0->OC_0)[int(0)]) = t0_1;

#line 158
	int32_t sp_5 = int(1);
	for (;;) {
#line 159
		bool _S25;

#line 159
		if (sp_5 > int(0)) {
#line 159
			_S25 = (*(&(kernelContext_9->globalParams_0->R_0)[int(1)])) == int(0);

#line 159
		} else {
#line 159
			_S25 = false;

#line 159
		}

#line 159
		if (_S25) {
		} else {
#line 159
			break;
		}

#line 160
		int32_t sp_6 = sp_5 - int(1);

#line 160
		int32_t _S26 = walk_0(*(&(kernelContext_9->globalParams_0->OC_0)[sp_6]), s_1, kernelContext_9);

		if ((*(&(kernelContext_9->globalParams_0->H_0)[_S26])) == int(1)) {
#line 163
			if ((*(&(kernelContext_9->globalParams_0->H_0)[_S26 + int(1)])) == vid_0) {
#line 164
				return int(1);
			}

#line 164
			sp_5 = sp_6;

#line 162
		} else {
#line 162
			int32_t sp_7;

#line 167
			if ((*(&(kernelContext_9->globalParams_0->H_0)[_S26])) == int(7)) {
#line 168
				int32_t _S27 = sp_6 + int(2);

#line 168
				if (_S27 > (*(&(kernelContext_9->globalParams_0->R_0)[int(21)]))) {
#line 168
					die_0(int(1), kernelContext_9);

					return int(1);
				}
				*(&(kernelContext_9->globalParams_0->OC_0)[sp_6]) = *(&(kernelContext_9->globalParams_0->H_0)[_S26 + int(3)]);
				*(&(kernelContext_9->globalParams_0->OC_0)[sp_6 + int(1)]) = *(&(kernelContext_9->globalParams_0->H_0)[_S26 + int(2)]);

#line 173
				sp_7 = _S27;

#line 167
			} else {
#line 167
				sp_7 = sp_6;

#line 167
			}

#line 167
			sp_5 = sp_7;

#line 162
		}

#line 159
	}

#line 178
	return int(0);
}

#line 126
static int32_t ext_0(int32_t s_2, int32_t x_1, int32_t t_4, KernelContext_0 *kernelContext_10) {
#line 126
	bool _S28;
	if (x_1 < int(0)) {
#line 127
		_S28 = true;

#line 127
	} else {
#line 127
		_S28 = x_1 > (*(&(kernelContext_10->globalParams_0->R_0)[int(22)]) - int(1));

#line 127
	}

#line 127
	if (_S28) {
#line 127
		die_0(int(1), kernelContext_10);

		return s_2;
	}
	if ((*(&(kernelContext_10->globalParams_0->R_0)[int(24)])) == int(1)) {
#line 132
		if ((*(&(kernelContext_10->globalParams_0->R_0)[int(29)])) > (*(&(kernelContext_10->globalParams_0->R_0)[int(33)]) - int(1))) {
#line 132
			die_0(int(1), kernelContext_10);

			return s_2;
		}
		*(&(kernelContext_10->globalParams_0->B_0)[x_1]) = t_4;
		*(&(kernelContext_10->globalParams_0->TR_0)[*(&(kernelContext_10->globalParams_0->R_0)[int(29)])]) = x_1;
		*(&(kernelContext_10->globalParams_0->R_0)[int(29)]) = *(&(kernelContext_10->globalParams_0->R_0)[int(29)]) + int(1);
		return s_2;
	}

#line 139
	reroot_0(s_2, kernelContext_10);

#line 139
	int32_t _S29 = alloc_0(int(4), kernelContext_10);

	*(&(kernelContext_10->globalParams_0->H_0)[_S29]) = int(1);
	*(&(kernelContext_10->globalParams_0->H_0)[_S29 + int(1)]) = int(0);
	*(&(kernelContext_10->globalParams_0->H_0)[_S29 + int(2)]) = int(0);
	*(&(kernelContext_10->globalParams_0->H_0)[_S29 + int(3)]) = int(0);
	int32_t old_1 = *(&(kernelContext_10->globalParams_0->B_0)[x_1]);
	*(&(kernelContext_10->globalParams_0->B_0)[x_1]) = t_4;
	*(&(kernelContext_10->globalParams_0->H_0)[s_2]) = int(2);
	*(&(kernelContext_10->globalParams_0->H_0)[s_2 + int(1)]) = x_1;
	*(&(kernelContext_10->globalParams_0->H_0)[s_2 + int(2)]) = old_1;
	*(&(kernelContext_10->globalParams_0->H_0)[s_2 + int(3)]) = _S29;
	return _S29;
}

#line 181
static int32_t unify_0(int32_t u0_0, int32_t v0_1, int32_t *s_3, KernelContext_0 *kernelContext_11) {
	*(&(kernelContext_11->globalParams_0->S_0)[int(0)]) = u0_0;
	*(&(kernelContext_11->globalParams_0->S_0)[int(1)]) = v0_1;

#line 184
	int32_t sp_8 = int(1);
	for (;;) {
#line 185
		bool _S30;

#line 185
		if (sp_8 > int(0)) {
#line 185
			_S30 = (*(&(kernelContext_11->globalParams_0->R_0)[int(1)])) == int(0);

#line 185
		} else {
#line 185
			_S30 = false;

#line 185
		}

#line 185
		if (_S30) {
		} else {
#line 185
			break;
		}

#line 186
		int32_t sp_9 = sp_8 - int(1);
		int32_t _S31 = int(2) * sp_9;

#line 187
		int32_t _S32 = walk_0(*(&(kernelContext_11->globalParams_0->S_0)[_S31]), *s_3, kernelContext_11);
		int32_t _S33 = _S31 + int(1);

#line 188
		int32_t _S34 = walk_0(*(&(kernelContext_11->globalParams_0->S_0)[_S33]), *s_3, kernelContext_11);
		int32_t *_S35 = (&(kernelContext_11->globalParams_0->H_0)[_S32]);

#line 189
		int32_t tu_0 = *_S35;
		int32_t tw_0 = *(&(kernelContext_11->globalParams_0->H_0)[_S34]);
		bool _S36 = (*_S35) == int(1);

#line 191
		bool _S37;

#line 191
		if (_S36) {
#line 191
			_S37 = tw_0 == int(1);

#line 191
		} else {
#line 191
			_S37 = false;

#line 191
		}

#line 191
		bool _S38;

#line 191
		if (_S37) {
#line 191
			_S38 = (*(&(kernelContext_11->globalParams_0->H_0)[_S32 + int(1)])) == (*(&(kernelContext_11->globalParams_0->H_0)[_S34 + int(1)]));

#line 191
		} else {
#line 191
			_S38 = false;

#line 191
		}

#line 191
		int32_t sp_10;

#line 191
		if (_S38) {
#line 191
			sp_10 = sp_9;

#line 191
		} else {
#line 191
			bool _S39;

			if (_S36) {
#line 195
				if (tw_0 == int(7)) {
#line 195
					int32_t _S40 = occurs_0(*(&(kernelContext_11->globalParams_0->H_0)[_S32 + int(1)]), _S34, *s_3, kernelContext_11);

#line 195
					_S39 = _S40 == int(1);

#line 195
				} else {
#line 195
					_S39 = false;

#line 195
				}

#line 195
				if (_S39) {
#line 196
					return int(0);
				}

#line 196
				int32_t _S41 = ext_0(*s_3, *(&(kernelContext_11->globalParams_0->H_0)[_S32 + int(1)]), _S34, kernelContext_11);

				*s_3 = _S41;

#line 198
				sp_10 = sp_9;

#line 194
			} else {
				if (tw_0 == int(1)) {
#line 201
					if (tu_0 == int(7)) {
#line 201
						int32_t _S42 = occurs_0(*(&(kernelContext_11->globalParams_0->H_0)[_S34 + int(1)]), _S32, *s_3, kernelContext_11);

#line 201
						_S39 = _S42 == int(1);

#line 201
					} else {
#line 201
						_S39 = false;

#line 201
					}

#line 201
					if (_S39) {
#line 202
						return int(0);
					}

#line 202
					int32_t _S43 = ext_0(*s_3, *(&(kernelContext_11->globalParams_0->H_0)[_S34 + int(1)]), _S32, kernelContext_11);

					*s_3 = _S43;

#line 204
					sp_10 = sp_9;

#line 200
				} else {
					if (tu_0 != tw_0) {
#line 207
						return int(0);
					} else {
#line 209
						if (tu_0 == int(2)) {
#line 209
							_S39 = true;

#line 209
						} else {
#line 209
							_S39 = tu_0 == int(3);

#line 209
						}

#line 209
						bool _S44;

#line 209
						if (_S39) {
#line 210
							if ((*(&(kernelContext_11->globalParams_0->H_0)[_S32 + int(2)])) != (*(&(kernelContext_11->globalParams_0->H_0)[_S34 + int(2)]))) {
#line 210
								_S44 = true;

#line 210
							} else {
#line 210
								_S44 = (*(&(kernelContext_11->globalParams_0->H_0)[_S32 + int(3)])) != (*(&(kernelContext_11->globalParams_0->H_0)[_S34 + int(3)]));

#line 210
							}

#line 210
							if (_S44) {
#line 211
								return int(0);
							}

#line 211
							sp_10 = sp_9;

#line 209
						} else {
							if (tu_0 == int(4)) {
#line 214
								_S44 = true;

#line 214
							} else {
#line 214
								_S44 = tu_0 == int(5);

#line 214
							}

#line 214
							if (_S44) {
#line 215
								if ((*(&(kernelContext_11->globalParams_0->H_0)[_S32 + int(1)])) != (*(&(kernelContext_11->globalParams_0->H_0)[_S34 + int(1)]))) {
#line 216
									return int(0);
								}

#line 216
								sp_10 = sp_9;

#line 214
							} else {
								if (tu_0 == int(7)) {
#line 220
									if ((_S31 + int(4)) > (*(&(kernelContext_11->globalParams_0->R_0)[int(16)]))) {
#line 220
										die_0(int(1), kernelContext_11);

										return int(0);
									}
									if (((*(&(kernelContext_11->globalParams_0->R_0)[int(14)])) & int(2)) == int(0)) {
#line 225
										*(&(kernelContext_11->globalParams_0->S_0)[_S31]) = *(&(kernelContext_11->globalParams_0->H_0)[_S32 + int(3)]);
										*(&(kernelContext_11->globalParams_0->S_0)[_S33]) = *(&(kernelContext_11->globalParams_0->H_0)[_S34 + int(3)]);
										*(&(kernelContext_11->globalParams_0->S_0)[_S31 + int(2)]) = *(&(kernelContext_11->globalParams_0->H_0)[_S32 + int(2)]);
										*(&(kernelContext_11->globalParams_0->S_0)[_S31 + int(3)]) = *(&(kernelContext_11->globalParams_0->H_0)[_S34 + int(2)]);

#line 224
									} else {
										*(&(kernelContext_11->globalParams_0->S_0)[_S31]) = *(&(kernelContext_11->globalParams_0->H_0)[_S32 + int(2)]);
										*(&(kernelContext_11->globalParams_0->S_0)[_S33]) = *(&(kernelContext_11->globalParams_0->H_0)[_S34 + int(2)]);
										*(&(kernelContext_11->globalParams_0->S_0)[_S31 + int(2)]) = *(&(kernelContext_11->globalParams_0->H_0)[_S32 + int(3)]);
										*(&(kernelContext_11->globalParams_0->S_0)[_S31 + int(3)]) = *(&(kernelContext_11->globalParams_0->H_0)[_S34 + int(3)]);

#line 224
									}

#line 224
									sp_10 = sp_9 + int(2);

#line 219
								} else {
#line 219
									sp_10 = sp_9;

#line 219
								}

#line 214
							}

#line 209
						}

#line 206
					}

#line 200
				}

#line 194
			}

#line 191
		}

#line 191
		sp_8 = sp_10;

#line 185
	}

#line 244
	return int(1);
}

#line 1568
static int32_t viable_0(int32_t pc0_0, int32_t fr_1, KernelContext_0 *kernelContext_12) {
#line 1569
	int32_t h0_0 = *(&(kernelContext_12->globalParams_0->R_0)[int(0)]);
	int32_t s0_0 = int(0);

	*(&(kernelContext_12->globalParams_0->RS_0)[int(0)]) = pc0_0;

	int32_t _S45 = (*(&(kernelContext_12->globalParams_0->R_0)[int(23)])) >> int(1);

#line 1574
	int32_t sp_11 = int(1);

#line 1574
	int32_t any_0 = int(0);
	for (;;) {
#line 1575
		bool _S46;

#line 1575
		if (sp_11 > int(0)) {
#line 1575
			_S46 = any_0 == int(0);

#line 1575
		} else {
#line 1575
			_S46 = false;

#line 1575
		}

#line 1575
		bool _S47;

#line 1575
		if (_S46) {
#line 1575
			_S47 = (*(&(kernelContext_12->globalParams_0->R_0)[int(1)])) == int(0);

#line 1575
		} else {
#line 1575
			_S47 = false;

#line 1575
		}

#line 1575
		if (_S47) {
		} else {
#line 1575
			break;
		}

#line 1576
		int32_t sp_12 = sp_11 - int(1);
		int32_t *_S48 = (&(kernelContext_12->globalParams_0->RS_0)[sp_12]);
		int32_t _S49 = *(&(kernelContext_12->globalParams_0->R_0)[int(29)]);

#line 1578
		int32_t go_0 = int(1);

#line 1578
		int32_t any_1 = any_0;

#line 1578
		int32_t pc_2 = *_S48;

#line 1578
		int32_t np_0 = int(0);

#line 1578
		int32_t sp_13 = sp_12;

		for (;;) {
#line 1581
			bool _S50;

#line 1581
			if (go_0 == int(1)) {
#line 1581
				_S50 = any_1 == int(0);

#line 1581
			} else {
#line 1581
				_S50 = false;

#line 1581
			}

#line 1581
			bool _S51;

#line 1581
			if (_S50) {
#line 1581
				_S51 = (*(&(kernelContext_12->globalParams_0->R_0)[int(1)])) == int(0);

#line 1581
			} else {
#line 1581
				_S51 = false;

#line 1581
			}

#line 1581
			if (_S51) {
			} else {
#line 1581
				break;
			}

#line 1582
			int32_t *_S52 = (&(kernelContext_12->globalParams_0->W_0)[pc_2]);

#line 1582
			int32_t op_0 = *_S52;

#line 1582
			int32_t sp_14;

#line 1582
			int32_t go_1;

#line 1582
			int32_t any_2;

#line 1582
			int32_t pc_3;

#line 1582
			int32_t np_1;
			if ((*_S52) == int(5)) {
#line 1584
				int32_t _S53 = _S45 + np_0;

#line 1584
				if ((_S53 + int(1)) > (*(&(kernelContext_12->globalParams_0->R_0)[int(23)]))) {
#line 1584
					any_2 = int(1);

#line 1584
					pc_3 = pc_2;

#line 1584
					np_1 = np_0;

#line 1584
				} else {
					int32_t _S54 = pc_2 + int(2);

#line 1587
					*(&(kernelContext_12->globalParams_0->RS_0)[_S53]) = _S54 + *(&(kernelContext_12->globalParams_0->W_0)[pc_2 + int(1)]);
					int32_t _S55 = np_0 + int(1);

#line 1588
					any_2 = any_1;

#line 1588
					pc_3 = _S54;

#line 1588
					np_1 = _S55;

#line 1584
				}

#line 1584
				go_1 = go_0;

#line 1584
				sp_14 = sp_13;

#line 1583
			} else {
#line 1583
				bool _S56;

#line 1592
				if (op_0 == int(6)) {
#line 1592
					_S56 = np_0 == int(0);

#line 1592
				} else {
#line 1592
					_S56 = false;

#line 1592
				}

#line 1592
				if (_S56) {
#line 1593
					int32_t _S57 = sp_13 + int(2);

#line 1593
					if (_S57 > _S45) {
#line 1593
						any_2 = int(1);

#line 1593
						sp_14 = sp_13;

#line 1593
					} else {
						int32_t _S58 = pc_2 + int(2);

#line 1596
						*(&(kernelContext_12->globalParams_0->RS_0)[sp_13]) = _S58;
						*(&(kernelContext_12->globalParams_0->RS_0)[sp_13 + int(1)]) = _S58 + *(&(kernelContext_12->globalParams_0->W_0)[pc_2 + int(1)]);

#line 1597
						any_2 = any_1;

#line 1597
						sp_14 = _S57;

#line 1593
					}

#line 1593
					go_1 = int(0);

#line 1593
					pc_3 = pc_2;

#line 1593
					np_1 = np_0;

#line 1592
				} else {
#line 1602
					if (op_0 == int(2)) {
#line 1602
						go_1 = int(0);

#line 1602
						any_2 = any_1;

#line 1602
						pc_3 = pc_2;

#line 1602
						np_1 = np_0;

#line 1602
					} else {
						bool _S59 = op_0 == int(3);

#line 1605
						bool _S60;

#line 1605
						if (_S59) {
#line 1605
							_S60 = true;

#line 1605
						} else {
#line 1605
							_S60 = op_0 == int(4);

#line 1605
						}

#line 1605
						if (_S60) {
#line 1606
							int32_t q_0 = pc_2 + int(1);

#line 1606
							int32_t _S61 = inst_0(&q_0, fr_1, kernelContext_12);

#line 1606
							int32_t _S62 = inst_0(&q_0, fr_1, kernelContext_12);

							int32_t _S63 = *(&(kernelContext_12->globalParams_0->R_0)[int(29)]);

#line 1609
							int32_t _S64 = unify_0(_S61, _S62, &s0_0, kernelContext_12);

							if (op_0 == int(4)) {
#line 1612
								for (;;) {
#line 1612
									if ((*(&(kernelContext_12->globalParams_0->R_0)[int(29)])) > _S63) {
									} else {
#line 1612
										break;
									}

#line 1613
									*(&(kernelContext_12->globalParams_0->R_0)[int(29)]) = *(&(kernelContext_12->globalParams_0->R_0)[int(29)]) - int(1);
									*(&(kernelContext_12->globalParams_0->B_0)[*(&(kernelContext_12->globalParams_0->TR_0)[*(&(kernelContext_12->globalParams_0->R_0)[int(29)])])]) = int(0);

#line 1612
								}

#line 1611
							}

#line 1617
							if (_S59 == (_S64 == int(1))) {
#line 1617
								sp_14 = int(1);

#line 1617
							} else {
#line 1617
								sp_14 = int(0);

#line 1617
							}
							if (sp_14 == int(0)) {
#line 1618
								go_1 = int(0);

#line 1618
								any_2 = any_1;

#line 1618
								pc_3 = pc_2;

#line 1618
								np_1 = np_0;

#line 1618
							} else {
								if (np_0 == int(0)) {
#line 1621
									go_1 = int(1);

#line 1621
									any_2 = pc_2;

#line 1621
									pc_3 = np_0;

#line 1621
								} else {
									int32_t np_2 = np_0 - int(1);
									int32_t *_S65 = (&(kernelContext_12->globalParams_0->RS_0)[_S45 + np_2]);

#line 1625
									go_1 = any_1;

#line 1625
									any_2 = *_S65;

#line 1625
									pc_3 = np_2;

#line 1621
								}

#line 1573
								int32_t _S66 = go_1;

								int32_t _S67 = any_2;

								int32_t _S68 = pc_3;

#line 1579
								go_1 = go_0;

#line 1579
								any_2 = _S66;

#line 1579
								pc_3 = _S67;

#line 1579
								np_1 = _S68;

#line 1618
							}

#line 1605
						} else {
#line 1605
							go_1 = go_0;

#line 1605
							any_2 = int(1);

#line 1605
							pc_3 = pc_2;

#line 1605
							np_1 = np_0;

#line 1605
						}

#line 1602
					}

#line 1602
					sp_14 = sp_13;

#line 1592
				}

#line 1583
			}

#line 1583
			go_0 = go_1;

#line 1583
			any_1 = any_2;

#line 1583
			pc_2 = pc_3;

#line 1583
			np_0 = np_1;

#line 1583
			sp_13 = sp_14;

#line 1581
		}

#line 1635
		for (;;) {
#line 1635
			if ((*(&(kernelContext_12->globalParams_0->R_0)[int(29)])) > _S49) {
			} else {
#line 1635
				break;
			}

#line 1636
			*(&(kernelContext_12->globalParams_0->R_0)[int(29)]) = *(&(kernelContext_12->globalParams_0->R_0)[int(29)]) - int(1);
			*(&(kernelContext_12->globalParams_0->B_0)[*(&(kernelContext_12->globalParams_0->TR_0)[*(&(kernelContext_12->globalParams_0->R_0)[int(29)])])]) = int(0);

#line 1635
		}

#line 1635
		sp_11 = sp_13;

#line 1635
		any_0 = any_1;

#line 1575
	}

#line 1640
	*(&(kernelContext_12->globalParams_0->R_0)[int(0)]) = h0_0;
	return any_0;
}

#line 441
static void cp_0(int32_t d_1, int32_t src_0, int32_t n_1, KernelContext_0 *kernelContext_13) {
#line 441
	int32_t i_3 = int(0);

	for (;;) {
#line 443
		if (i_3 < n_1) {
		} else {
#line 443
			break;
		}

#line 444
		*(&(kernelContext_13->globalParams_0->H_0)[d_1 + i_3]) = *(&(kernelContext_13->globalParams_0->H_0)[src_0 + i_3]);

#line 444
		i_3 = i_3 + int(1);

#line 443
	}

	return;
}

#line 1644
static int32_t gc_term_0(int32_t t0_2, int32_t delta_0, KernelContext_0 *kernelContext_14) {
#line 1644
	int32_t go_2;

#line 1644
	int32_t t_5;

#line 1644
	bool _S69;

#line 1644
	bool _S70;

#line 1644
	bool _S71;

	*(&(kernelContext_14->globalParams_0->S_0)[int(0)]) = int(8);
	*(&(kernelContext_14->globalParams_0->S_0)[int(1)]) = t0_2;

#line 1647
	int32_t sp_15 = int(1);
	for (;;) {
#line 1648
		bool _S72;

#line 1648
		if (sp_15 > int(0)) {
#line 1648
			_S72 = (*(&(kernelContext_14->globalParams_0->R_0)[int(1)])) == int(0);

#line 1648
		} else {
#line 1648
			_S72 = false;

#line 1648
		}

#line 1648
		if (_S72) {
		} else {
#line 1648
			break;
		}

#line 1649
		int32_t sp_16 = sp_15 - int(1);
		int32_t _S73 = int(2) * sp_16;

#line 1650
		int32_t hole_1 = *(&(kernelContext_14->globalParams_0->S_0)[_S73]);
		int32_t _S74 = _S73 + int(1);

#line 1651
		int32_t *_S75 = (&(kernelContext_14->globalParams_0->S_0)[_S74]);

#line 1651
		int32_t go_3 = int(1);

#line 1651
		int32_t t_6 = *_S75;

		for (;;) {
#line 1654
			if (go_3 == int(1)) {
			} else {
#line 1654
				break;
			}
			if ((*(&(kernelContext_14->globalParams_0->H_0)[t_6])) == int(1)) {
#line 1656
				_S69 = t_6 >= (*(&(kernelContext_14->globalParams_0->R_0)[int(36)]));

#line 1656
			} else {
#line 1656
				_S69 = false;

#line 1656
			}

#line 1656
			if (_S69) {
#line 1656
				_S70 = ((*(&(kernelContext_14->globalParams_0->R_0)[int(14)])) & int(4)) == int(0);

#line 1656
			} else {
#line 1656
				_S70 = false;

#line 1656
			}

#line 1656
			if (_S70) {
#line 1657
				int32_t *_S76 = (&(kernelContext_14->globalParams_0->H_0)[t_6 + int(1)]);

#line 1657
				int32_t id_1 = *_S76;
				if ((*_S76) >= int(0)) {
#line 1658
					_S71 = id_1 < (*(&(kernelContext_14->globalParams_0->R_0)[int(22)]));

#line 1658
				} else {
#line 1658
					_S71 = false;

#line 1658
				}

#line 1658
				if (_S71) {
#line 1659
					int32_t *_S77 = (&(kernelContext_14->globalParams_0->B_0)[id_1]);

#line 1659
					int32_t b_1 = *_S77;
					if ((*_S77) > int(0)) {
#line 1660
						go_2 = int(1);

#line 1660
						t_5 = b_1;

#line 1660
					} else {
#line 1660
						go_2 = int(0);

#line 1660
						t_5 = t_6;

#line 1660
					}

#line 1658
				} else {
#line 1658
					go_2 = int(0);

#line 1658
					t_5 = t_6;

#line 1658
				}

#line 1656
			} else {
#line 1656
				go_2 = int(0);

#line 1656
				t_5 = t_6;

#line 1656
			}

#line 1656
			go_3 = go_2;

#line 1656
			t_6 = t_5;

#line 1654
		}

#line 1667
		if (t_6 < (*(&(kernelContext_14->globalParams_0->R_0)[int(36)]))) {
#line 1667
			go_2 = t_6;

#line 1667
			t_5 = sp_16;

#line 1667
		} else {
			if ((*(&(kernelContext_14->globalParams_0->H_0)[t_6])) == int(15)) {
#line 1670
				go_2 = *(&(kernelContext_14->globalParams_0->H_0)[t_6 + int(1)]);

#line 1670
				t_5 = sp_16;

#line 1670
			} else {
				if ((*(&(kernelContext_14->globalParams_0->H_0)[t_6])) == int(1)) {
#line 1674
					int32_t *_S78 = (&(kernelContext_14->globalParams_0->H_0)[t_6 + int(1)]);

#line 1674
					int32_t id_2 = *_S78;
					bool _S79 = (*_S78) >= int(0);

#line 1675
					if (_S79) {
#line 1675
						_S69 = id_2 < (*(&(kernelContext_14->globalParams_0->R_0)[int(22)]));

#line 1675
					} else {
#line 1675
						_S69 = false;

#line 1675
					}

#line 1675
					if (_S69) {
#line 1675
						_S70 = (*(&(kernelContext_14->globalParams_0->B_0)[id_2])) < int(0);

#line 1675
					} else {
#line 1675
						_S70 = false;

#line 1675
					}

#line 1675
					if (_S70) {
#line 1675
						go_2 = int(0) - *(&(kernelContext_14->globalParams_0->B_0)[id_2]) - int(1);

#line 1675
					} else {
#line 1675
						int32_t _S80 = alloc_0(int(4), kernelContext_14);

#line 1675
						cp_0(_S80, t_6, int(4), kernelContext_14);

#line 1680
						int32_t r_1 = _S80 - delta_0;
						if (_S79) {
#line 1681
							_S71 = id_2 < (*(&(kernelContext_14->globalParams_0->R_0)[int(22)]));

#line 1681
						} else {
#line 1681
							_S71 = false;

#line 1681
						}

#line 1681
						if (_S71) {
#line 1682
							*(&(kernelContext_14->globalParams_0->H_0)[_S80 + int(1)]) = *(&(kernelContext_14->globalParams_0->R_0)[int(39)]);
							*(&(kernelContext_14->globalParams_0->R_0)[int(39)]) = *(&(kernelContext_14->globalParams_0->R_0)[int(39)]) + int(1);
							*(&(kernelContext_14->globalParams_0->B_0)[id_2]) = int(0) - r_1 - int(1);

#line 1681
						}

#line 1681
						go_2 = r_1;

#line 1675
					}

#line 1675
					t_5 = sp_16;

#line 1673
				} else {
#line 1688
					if ((*(&(kernelContext_14->globalParams_0->H_0)[t_6])) == int(7)) {
#line 1689
						if ((_S73 + int(4)) > (*(&(kernelContext_14->globalParams_0->R_0)[int(16)]))) {
#line 1689
							die_0(int(1), kernelContext_14);

							return int(16);
						}

#line 1691
						int32_t _S81 = alloc_0(int(4), kernelContext_14);

						*(&(kernelContext_14->globalParams_0->H_0)[_S81]) = int(7);
						int32_t _S82 = t_6 + int(1);

#line 1695
						*(&(kernelContext_14->globalParams_0->H_0)[_S81 + int(1)]) = *(&(kernelContext_14->globalParams_0->H_0)[_S82]);
						int32_t r_2 = _S81 - delta_0;
						*(&(kernelContext_14->globalParams_0->S_0)[_S73]) = _S81 + int(3);
						*(&(kernelContext_14->globalParams_0->S_0)[_S74]) = *(&(kernelContext_14->globalParams_0->H_0)[t_6 + int(3)]);
						*(&(kernelContext_14->globalParams_0->S_0)[_S73 + int(2)]) = _S81 + int(2);
						*(&(kernelContext_14->globalParams_0->S_0)[_S73 + int(3)]) = *(&(kernelContext_14->globalParams_0->H_0)[t_6 + int(2)]);
						int32_t _S83 = sp_16 + int(2);
						*(&(kernelContext_14->globalParams_0->H_0)[t_6]) = int(15);
						*(&(kernelContext_14->globalParams_0->H_0)[_S82]) = r_2;

#line 1703
						go_2 = r_2;

#line 1703
						t_5 = _S83;

#line 1688
					} else {
#line 1688
						int32_t _S84 = alloc_0(int(4), kernelContext_14);

#line 1688
						cp_0(_S84, t_6, int(4), kernelContext_14);

#line 1707
						int32_t r_3 = _S84 - delta_0;
						*(&(kernelContext_14->globalParams_0->H_0)[t_6]) = int(15);
						*(&(kernelContext_14->globalParams_0->H_0)[t_6 + int(1)]) = r_3;

#line 1709
						go_2 = r_3;

#line 1709
						t_5 = sp_16;

#line 1688
					}

#line 1673
				}

#line 1670
			}

#line 1667
		}

#line 1714
		*(&(kernelContext_14->globalParams_0->H_0)[hole_1]) = go_2;

#line 1714
		sp_15 = t_5;

#line 1648
	}

#line 1716
	return *(&(kernelContext_14->globalParams_0->H_0)[int(8)]);
}

static int32_t gc_frame_0(int32_t f_0, int32_t delta_1, KernelContext_0 *kernelContext_15) {
#line 1720
	if (f_0 < (*(&(kernelContext_15->globalParams_0->R_0)[int(36)]))) {
#line 1721
		return f_0;
	}
	int32_t _S85 = f_0 - int(1);

#line 1723
	int32_t *_S86 = (&(kernelContext_15->globalParams_0->H_0)[_S85]);

#line 1723
	int32_t h_0 = *_S86;
	if ((*_S86) < int(0)) {
#line 1725
		return int(0) - h_0 - int(1);
	}

#line 1725
	int32_t _S87 = alloc_0(h_0 + int(1), kernelContext_15);

	*(&(kernelContext_15->globalParams_0->H_0)[_S87]) = h_0;
	int32_t nf_0 = _S87 + int(1);
	int32_t fin_0 = nf_0 - delta_1;
	*(&(kernelContext_15->globalParams_0->H_0)[_S85]) = int(0) - fin_0 - int(1);

#line 1731
	int32_t i_4 = int(0);

	for (;;) {
#line 1733
		bool _S88;

#line 1733
		if (i_4 < h_0) {
#line 1733
			_S88 = (*(&(kernelContext_15->globalParams_0->R_0)[int(1)])) == int(0);

#line 1733
		} else {
#line 1733
			_S88 = false;

#line 1733
		}

#line 1733
		if (_S88) {
		} else {
#line 1733
			break;
		}

#line 1733
		int32_t _S89 = gc_term_0(*(&(kernelContext_15->globalParams_0->H_0)[f_0 + i_4]), delta_1, kernelContext_15);

		*(&(kernelContext_15->globalParams_0->H_0)[nf_0 + i_4]) = _S89;

#line 1735
		i_4 = i_4 + int(1);

#line 1733
	}

#line 1738
	return fin_0;
}

static int32_t gc_goals_0(int32_t g0_0, int32_t delta_2, KernelContext_0 *kernelContext_16) {
#line 1741
	int32_t g_0 = g0_0;

#line 1741
	int32_t prev_0 = int(0);

#line 1741
	int32_t head_0 = int(0);

	for (;;) {
#line 1745
		bool _S90;

#line 1745
		if (g_0 != int(0)) {
#line 1745
			_S90 = (*(&(kernelContext_16->globalParams_0->R_0)[int(1)])) == int(0);

#line 1745
		} else {
#line 1745
			_S90 = false;

#line 1745
		}

#line 1745
		if (_S90) {
		} else {
#line 1745
			break;
		}

#line 1745
		int32_t _S91 = alloc_0(int(3), kernelContext_16);

		*(&(kernelContext_16->globalParams_0->H_0)[_S91]) = *(&(kernelContext_16->globalParams_0->H_0)[g_0]);
		*(&(kernelContext_16->globalParams_0->H_0)[_S91 + int(2)]) = int(0);

#line 1748
		int32_t _S92 = gc_frame_0(*(&(kernelContext_16->globalParams_0->H_0)[g_0 + int(1)]), delta_2, kernelContext_16);

		*(&(kernelContext_16->globalParams_0->H_0)[_S91 + int(1)]) = _S92;
		if (prev_0 != int(0)) {
#line 1752
			*(&(kernelContext_16->globalParams_0->H_0)[prev_0 + int(2)]) = _S91 - delta_2;

#line 1751
		} else {
#line 1751
			head_0 = _S91 - delta_2;

#line 1751
		}

#line 1751
		g_0 = *(&(kernelContext_16->globalParams_0->H_0)[g_0 + int(2)]);

#line 1751
		prev_0 = _S91;

#line 1745
	}

#line 1759
	return head_0;
}

static int32_t gc_log_0(int32_t g0_1, int32_t delta_3, KernelContext_0 *kernelContext_17) {
#line 1762
	int32_t g_1 = g0_1;

#line 1762
	int32_t prev_1 = int(0);

#line 1762
	int32_t head_1 = int(0);

	for (;;) {
#line 1766
		bool _S93;

#line 1766
		if (g_1 != int(0)) {
#line 1766
			_S93 = (*(&(kernelContext_17->globalParams_0->R_0)[int(1)])) == int(0);

#line 1766
		} else {
#line 1766
			_S93 = false;

#line 1766
		}

#line 1766
		if (_S93) {
		} else {
#line 1766
			break;
		}

#line 1767
		int32_t k_2 = *(&(kernelContext_17->globalParams_0->H_0)[g_1 + int(1)]);

#line 1767
		int32_t _S94 = alloc_0(int(4), kernelContext_17);

		*(&(kernelContext_17->globalParams_0->H_0)[_S94]) = *(&(kernelContext_17->globalParams_0->H_0)[g_1]);
		*(&(kernelContext_17->globalParams_0->H_0)[_S94 + int(1)]) = k_2;
		*(&(kernelContext_17->globalParams_0->H_0)[_S94 + int(3)]) = int(0);

#line 1771
		int32_t _S95 = alloc_0(k_2 + int(1), kernelContext_17);

		*(&(kernelContext_17->globalParams_0->H_0)[_S94 + int(2)]) = _S95 - delta_3;

#line 1773
		int32_t i_5 = int(0);

		for (;;) {
#line 1775
			bool _S96;

#line 1775
			if (i_5 < k_2) {
#line 1775
				_S96 = (*(&(kernelContext_17->globalParams_0->R_0)[int(1)])) == int(0);

#line 1775
			} else {
#line 1775
				_S96 = false;

#line 1775
			}

#line 1775
			if (_S96) {
			} else {
#line 1775
				break;
			}

#line 1775
			int32_t _S97 = gc_term_0(*(&(kernelContext_17->globalParams_0->H_0)[*(&(kernelContext_17->globalParams_0->H_0)[g_1 + int(2)]) + i_5]), delta_3, kernelContext_17);

			*(&(kernelContext_17->globalParams_0->H_0)[_S95 + i_5]) = _S97;

#line 1777
			i_5 = i_5 + int(1);

#line 1775
		}

#line 1780
		if (prev_1 != int(0)) {
#line 1781
			*(&(kernelContext_17->globalParams_0->H_0)[prev_1 + int(3)]) = _S94 - delta_3;

#line 1780
		} else {
#line 1780
			head_1 = _S94 - delta_3;

#line 1780
		}

#line 1780
		g_1 = *(&(kernelContext_17->globalParams_0->H_0)[g_1 + int(3)]);

#line 1780
		prev_1 = _S94;

#line 1766
	}

#line 1788
	return head_1;
}

static int32_t gc_vars_0(int32_t g0_2, int32_t delta_4, KernelContext_0 *kernelContext_18) {
#line 1791
	int32_t g_2 = g0_2;

#line 1791
	int32_t head_2 = int(0);

#line 1791
	int32_t prev_2 = int(0);

	for (;;) {
#line 1795
		bool _S98;

#line 1795
		if (g_2 != int(0)) {
#line 1795
			_S98 = (*(&(kernelContext_18->globalParams_0->R_0)[int(1)])) == int(0);

#line 1795
		} else {
#line 1795
			_S98 = false;

#line 1795
		}

#line 1795
		if (_S98) {
		} else {
#line 1795
			break;
		}

#line 1795
		int32_t _S99;

		if (head_2 == int(0)) {
#line 1797
			_S99 = int(0);

#line 1797
		} else {
#line 1797
			_S99 = head_2 + delta_4;

#line 1797
		}

#line 1797
		int32_t s_4 = _S99;

#line 1797
		int32_t seen_0 = int(0);
		for (;;) {
#line 1798
			bool _S100;

#line 1798
			if (s_4 != int(0)) {
#line 1798
				_S100 = seen_0 == int(0);

#line 1798
			} else {
#line 1798
				_S100 = false;

#line 1798
			}

#line 1798
			if (_S100) {
			} else {
#line 1798
				break;
			}

#line 1799
			if ((*(&(kernelContext_18->globalParams_0->H_0)[s_4])) == (*(&(kernelContext_18->globalParams_0->H_0)[g_2]))) {
#line 1799
				seen_0 = int(1);

#line 1799
			}

			int32_t _S101 = s_4 + int(2);

#line 1802
			if ((*(&(kernelContext_18->globalParams_0->H_0)[_S101])) == int(0)) {
#line 1802
				s_4 = int(0);

#line 1802
			} else {
#line 1802
				s_4 = *(&(kernelContext_18->globalParams_0->H_0)[_S101]) + delta_4;

#line 1802
			}

#line 1798
		}

#line 1804
		if (seen_0 == int(0)) {
#line 1804
			int32_t _S102 = alloc_0(int(3), kernelContext_18);

			*(&(kernelContext_18->globalParams_0->H_0)[_S102]) = *(&(kernelContext_18->globalParams_0->H_0)[g_2]);
			*(&(kernelContext_18->globalParams_0->H_0)[_S102 + int(2)]) = int(0);

#line 1807
			int32_t _S103 = gc_term_0(*(&(kernelContext_18->globalParams_0->H_0)[g_2 + int(1)]), delta_4, kernelContext_18);

			*(&(kernelContext_18->globalParams_0->H_0)[_S102 + int(1)]) = _S103;

#line 1809
			int32_t head_3;
			if (prev_2 != int(0)) {
#line 1811
				*(&(kernelContext_18->globalParams_0->H_0)[prev_2 + int(2)]) = _S102 - delta_4;

#line 1811
				head_3 = head_2;

#line 1810
			} else {
#line 1810
				head_3 = _S102 - delta_4;

#line 1810
			}

#line 1810
			head_2 = head_3;

#line 1810
			prev_2 = _S102;

#line 1804
		}

#line 1804
		g_2 = *(&(kernelContext_18->globalParams_0->H_0)[g_2 + int(2)]);

#line 1795
	}

#line 1819
	return head_2;
}

static void gc_0(KernelContext_0 *kernelContext_19) {
#line 1823
	int32_t *_S104 = (&(kernelContext_19->globalParams_0->R_0)[int(0)]);

#line 1823
	int32_t top0_0 = *_S104;
	int32_t delta_5 = *_S104 - *(&(kernelContext_19->globalParams_0->R_0)[int(36)]);
	*(&(kernelContext_19->globalParams_0->R_0)[int(39)]) = int(0);
	int32_t *_S105 = (&(kernelContext_19->globalParams_0->R_0)[int(25)]);

#line 1826
	int32_t _S106 = gc_goals_0(*(&(kernelContext_19->globalParams_0->R_0)[int(25)]), delta_5, kernelContext_19);

#line 1826
	*_S105 = _S106;
	int32_t *_S107 = (&(kernelContext_19->globalParams_0->R_0)[int(26)]);

#line 1827
	int32_t _S108 = gc_log_0(*(&(kernelContext_19->globalParams_0->R_0)[int(26)]), delta_5, kernelContext_19);

#line 1827
	*_S107 = _S108;
	int32_t *_S109 = (&(kernelContext_19->globalParams_0->R_0)[int(27)]);

#line 1828
	int32_t _S110 = gc_vars_0(*(&(kernelContext_19->globalParams_0->R_0)[int(27)]), delta_5, kernelContext_19);

#line 1828
	*_S109 = _S110;

#line 1828
	int32_t i_6 = int(0);

	for (;;) {
#line 1830
		bool _S111;

#line 1830
		if (i_6 < (*(&(kernelContext_19->globalParams_0->R_0)[int(37)]))) {
#line 1830
			_S111 = i_6 < (*(&(kernelContext_19->globalParams_0->R_0)[int(22)]));

#line 1830
		} else {
#line 1830
			_S111 = false;

#line 1830
		}

#line 1830
		if (_S111) {
		} else {
#line 1830
			break;
		}

#line 1831
		*(&(kernelContext_19->globalParams_0->B_0)[i_6]) = int(0);

#line 1831
		i_6 = i_6 + int(1);

#line 1830
	}

	*(&(kernelContext_19->globalParams_0->R_0)[int(37)]) = *(&(kernelContext_19->globalParams_0->R_0)[int(39)]);
	*(&(kernelContext_19->globalParams_0->R_0)[int(29)]) = int(0);
	int32_t size_0 = *(&(kernelContext_19->globalParams_0->R_0)[int(0)]) - top0_0;

#line 1836
	i_6 = int(0);

	for (;;) {
#line 1838
		if (i_6 < size_0) {
		} else {
#line 1838
			break;
		}

#line 1839
		*(&(kernelContext_19->globalParams_0->H_0)[*(&(kernelContext_19->globalParams_0->R_0)[int(36)]) + i_6]) = *(&(kernelContext_19->globalParams_0->H_0)[top0_0 + i_6]);

#line 1839
		i_6 = i_6 + int(1);

#line 1838
	}

	*(&(kernelContext_19->globalParams_0->R_0)[int(0)]) = *(&(kernelContext_19->globalParams_0->R_0)[int(36)]) + size_0;
	int32_t *_S112 = (&(kernelContext_19->globalParams_0->R_0)[int(38)]);

#line 1843
	int32_t _S113 = int(2) * size_0;

#line 1843
	if (_S113 > int(65536)) {
#line 1843
		i_6 = _S113;

#line 1843
	} else {
#line 1843
		i_6 = int(65536);

#line 1843
	}

#line 1843
	*_S112 = i_6;
	*(&(kernelContext_19->globalParams_0->R_0)[int(31)]) = *(&(kernelContext_19->globalParams_0->R_0)[int(31)]) + int(1);
	return;
}

#line 53
static int64_t ld64_0(int32_t a_0, KernelContext_0 *kernelContext_20) {
#line 54
	return int64_t(uint64_t(uint32_t(*(&(kernelContext_20->globalParams_0->H_0)[a_0]))) | (uint64_t(uint32_t(*(&(kernelContext_20->globalParams_0->H_0)[a_0 + int(1)]))) << int(32)));
}

#line 62
static double ldf_0(int32_t a_1, KernelContext_0 *kernelContext_21) {
#line 63
	return (U32_asdouble((uint32_t(*(&(kernelContext_21->globalParams_0->H_0)[a_1]))), (uint32_t(*(&(kernelContext_21->globalParams_0->H_0)[a_1 + int(1)])))));
}

static void stf_0(int32_t a_2, double x_2, KernelContext_0 *kernelContext_22) {
#line 67
	uint32_t lo_0;
	uint32_t hi_0;
	F64_asuint((x_2), (&lo_0), (&hi_0));
	*(&(kernelContext_22->globalParams_0->H_0)[a_2]) = int32_t(lo_0);
	*(&(kernelContext_22->globalParams_0->H_0)[a_2 + int(1)]) = int32_t(hi_0);
	return;
}

#line 952
static int32_t arith_0(int32_t aop_0, int32_t x_3, int32_t y_0, KernelContext_0 *kernelContext_23) {
#line 953
	int32_t *_S114 = (&(kernelContext_23->globalParams_0->H_0)[x_3]);

#line 953
	int32_t tx_0 = *_S114;
	int32_t ty_0 = *(&(kernelContext_23->globalParams_0->H_0)[y_0]);

#line 954
	bool _S115;

	if ((*_S114) == int(4)) {
#line 956
		_S115 = ty_0 == int(4);

#line 956
	} else {
#line 956
		_S115 = false;

#line 956
	}

#line 956
	if (_S115) {
#line 956
		if (aop_0 == int(8)) {
#line 956
			_S115 = true;

#line 956
		} else {
#line 956
			if (aop_0 == int(9)) {
#line 956
				_S115 = true;

#line 956
			} else {
#line 956
				_S115 = aop_0 == int(10);

#line 956
			}

#line 956
		}

#line 956
	} else {
#line 956
		_S115 = false;

#line 956
	}

#line 956
	int32_t r_4;

#line 956
	if (_S115) {
#line 956
		int32_t _S116 = mk_0(int(4), kernelContext_23);

		int32_t p_0 = *(&(kernelContext_23->globalParams_0->H_0)[x_3 + int(1)]);
		int32_t q_1 = *(&(kernelContext_23->globalParams_0->H_0)[y_0 + int(1)]);
		if (aop_0 == int(8)) {
#line 961
			int32_t *_S117 = (&(kernelContext_23->globalParams_0->H_0)[_S116 + int(1)]);

#line 961
			if (p_0 != int(0)) {
#line 961
				_S115 = q_1 != int(0);

#line 961
			} else {
#line 961
				_S115 = false;

#line 961
			}

#line 961
			if (_S115) {
#line 961
				r_4 = int(1);

#line 961
			} else {
#line 961
				r_4 = int(0);

#line 961
			}

#line 961
			*_S117 = r_4;

#line 960
		} else {
			if (aop_0 == int(9)) {
#line 964
				int32_t *_S118 = (&(kernelContext_23->globalParams_0->H_0)[_S116 + int(1)]);

#line 964
				if (p_0 != int(0)) {
#line 964
					_S115 = true;

#line 964
				} else {
#line 964
					_S115 = q_1 != int(0);

#line 964
				}

#line 964
				if (_S115) {
#line 964
					r_4 = int(1);

#line 964
				} else {
#line 964
					r_4 = int(0);

#line 964
				}

#line 964
				*_S118 = r_4;

#line 963
			} else {
				int32_t *_S119 = (&(kernelContext_23->globalParams_0->H_0)[_S116 + int(1)]);

#line 966
				if ((p_0 != int(0)) != (q_1 != int(0))) {
#line 966
					r_4 = int(1);

#line 966
				} else {
#line 966
					r_4 = int(0);

#line 966
				}

#line 966
				*_S119 = r_4;

#line 963
			}

#line 960
		}

#line 960
		r_4 = _S116;

#line 956
	} else {
#line 956
		r_4 = int(0);

#line 956
	}

#line 970
	bool _S120 = tx_0 == int(3);

#line 970
	if (_S120) {
#line 970
		_S115 = aop_0 > int(7);

#line 970
	} else {
#line 970
		_S115 = false;

#line 970
	}

#line 970
	if (_S115) {
#line 971
		return int(0);
	}
	bool _S121 = tx_0 == int(2);

#line 973
	if (_S121) {
#line 973
		_S115 = true;

#line 973
	} else {
#line 973
		_S115 = _S120;

#line 973
	}

#line 973
	if (_S115) {
#line 973
		_S115 = tx_0 == ty_0;

#line 973
	} else {
#line 973
		_S115 = false;

#line 973
	}

#line 973
	if (_S115) {
#line 974
		bool _S122 = aop_0 == int(4);

#line 974
		if (_S122) {
#line 974
			_S115 = true;

#line 974
		} else {
#line 974
			_S115 = aop_0 == int(5);

#line 974
		}

#line 974
		if (_S115) {
#line 974
			int32_t _S123 = mk_0(int(4), kernelContext_23);

			if (_S121) {
#line 976
				int64_t _S124 = ld64_0(x_3 + int(2), kernelContext_23);

#line 976
				int64_t _S125 = ld64_0(y_0 + int(2), kernelContext_23);

				int32_t *_S126 = (&(kernelContext_23->globalParams_0->H_0)[_S123 + int(1)]);

#line 979
				if (_S122) {
#line 979
					if (_S124 < _S125) {
#line 979
						r_4 = int(1);

#line 979
					} else {
#line 979
						r_4 = int(0);

#line 979
					}

#line 979
				} else {
#line 979
					if (_S124 <= _S125) {
#line 979
						r_4 = int(1);

#line 979
					} else {
#line 979
						r_4 = int(0);

#line 979
					}

#line 979
				}

#line 979
				*_S126 = r_4;

#line 976
			} else {
#line 976
				double _S127 = ldf_0(x_3 + int(2), kernelContext_23);

#line 976
				double _S128 = ldf_0(y_0 + int(2), kernelContext_23);

#line 983
				int32_t *_S129 = (&(kernelContext_23->globalParams_0->H_0)[_S123 + int(1)]);

#line 983
				if (_S122) {
#line 983
					if (_S127 < _S128) {
#line 983
						r_4 = int(1);

#line 983
					} else {
#line 983
						r_4 = int(0);

#line 983
					}

#line 983
				} else {
#line 983
					if (_S127 <= _S128) {
#line 983
						r_4 = int(1);

#line 983
					} else {
#line 983
						r_4 = int(0);

#line 983
					}

#line 983
				}

#line 983
				*_S129 = r_4;

#line 976
			}

#line 976
			r_4 = _S123;

#line 974
		} else {
#line 986
			if (_S121) {
#line 986
				int32_t _S130 = mk_0(int(2), kernelContext_23);

				int32_t a_3 = *(&(kernelContext_23->globalParams_0->H_0)[x_3 + int(2)]);
				int32_t b_2 = *(&(kernelContext_23->globalParams_0->H_0)[y_0 + int(2)]);

#line 989
				int32_t q_2;

				if (aop_0 == int(1)) {
#line 991
					q_2 = int32_t(uint32_t(a_3) + uint32_t(b_2));

#line 991
				} else {
					if (aop_0 == int(2)) {
#line 994
						q_2 = int32_t(uint32_t(a_3) - uint32_t(b_2));

#line 994
					} else {
						if (aop_0 == int(3)) {
#line 997
							q_2 = int32_t(uint32_t(a_3) * uint32_t(b_2));

#line 997
						} else {
							if (aop_0 == int(8)) {
#line 1000
								q_2 = int32_t(uint32_t(a_3) & uint32_t(b_2));

#line 1000
							} else {
								if (aop_0 == int(9)) {
#line 1003
									q_2 = int32_t(uint32_t(a_3) | uint32_t(b_2));

#line 1003
								} else {
									if (aop_0 == int(10)) {
#line 1006
										q_2 = int32_t(uint32_t(a_3) ^ uint32_t(b_2));

#line 1006
									} else {
										if (aop_0 == int(11)) {
#line 1009
											q_2 = int32_t(uint32_t(a_3) << (uint32_t(b_2) & 31U));

#line 1009
										} else {
											if (aop_0 == int(12)) {
#line 1012
												q_2 = a_3 >> int32_t(uint32_t(b_2) & 31U);

#line 1012
											} else {
												if (b_2 == int(0)) {
#line 1015
													q_2 = int(0);

#line 1015
												} else {
													if (a_3 == int(-2147483648)) {
#line 1018
														_S115 = b_2 == int(-1);

#line 1018
													} else {
#line 1018
														_S115 = false;

#line 1018
													}

#line 1018
													if (_S115) {
#line 1019
														if (aop_0 == int(6)) {
#line 1019
															q_2 = a_3;

#line 1019
														} else {
#line 1019
															q_2 = int(0);

#line 1019
														}

#line 1018
													} else {
														if (aop_0 == int(6)) {
#line 1024
															int32_t _S131 = a_3 / b_2;

#line 1024
															q_2 = _S131;

#line 1023
														} else {
															int32_t _S132 = a_3 % b_2;

#line 1026
															q_2 = _S132;

#line 1023
														}

#line 1018
													}

#line 1015
												}

#line 1012
											}

#line 1009
										}

#line 1006
									}

#line 1003
								}

#line 1000
							}

#line 997
						}

#line 994
					}

#line 991
				}

#line 1038
				*(&(kernelContext_23->globalParams_0->H_0)[_S130 + int(2)]) = q_2;
				int32_t *_S133 = (&(kernelContext_23->globalParams_0->H_0)[_S130 + int(3)]);

#line 1039
				if (q_2 < int(0)) {
#line 1039
					r_4 = int(-1);

#line 1039
				} else {
#line 1039
					r_4 = int(0);

#line 1039
				}

#line 1039
				*_S133 = r_4;

#line 1039
				r_4 = _S130;

#line 986
			} else {
#line 1041
				if (aop_0 == int(6)) {
#line 1041
					_S115 = true;

#line 1041
				} else {
#line 1041
					_S115 = aop_0 == int(7);

#line 1041
				}

#line 1041
				if (_S115) {
				} else {
#line 1041
					int32_t _S134 = mk_0(int(3), kernelContext_23);

#line 1041
					double _S135 = ldf_0(x_3 + int(2), kernelContext_23);

#line 1041
					double _S136 = ldf_0(y_0 + int(2), kernelContext_23);

#line 1047
					double _S137 = _S135 * _S136;

#line 1047
					double q_3;
					if (aop_0 == int(1)) {
#line 1048
						q_3 = _S135 + _S136;

#line 1048
					} else {
#line 1048
						q_3 = _S137;

#line 1048
					}

					if (aop_0 == int(2)) {
#line 1051
						q_3 = _S135 - _S136;

#line 1051
					}

#line 1051
					stf_0(_S134 + int(2), q_3, kernelContext_23);

#line 1051
					r_4 = _S134;

#line 1041
				}

#line 986
			}

#line 974
		}

#line 973
	}

#line 1059
	return r_4;
}

#line 1847
static int32_t dfs_0(int32_t resume_0, KernelContext_0 *kernelContext_24) {
#line 1847
	bool _S138;

#line 1847
	GlobalParams_0 *_S139;
	int32_t _S140 = *(&(kernelContext_24->globalParams_0->R_0)[int(25)]);
	int32_t _S141 = *(&(kernelContext_24->globalParams_0->R_0)[int(26)]);
	int32_t _S142 = *(&(kernelContext_24->globalParams_0->R_0)[int(27)]);

	int32_t pc_4 = int(0);

	*(&(kernelContext_24->globalParams_0->R_0)[int(11)]) = int(0);
	int32_t s0_1 = int(0);

#line 1856
	int32_t go_4 = int(1);

#line 1856
	int32_t bt_0 = resume_0;

#line 1856
	int32_t gs_0 = _S140;

#line 1856
	int32_t vars_0 = _S142;

#line 1856
	int32_t lg_0 = _S141;
	for (;;) {
#line 1857
		bool _S143;

#line 1857
		if (go_4 == int(1)) {
#line 1857
			_S143 = (*(&(kernelContext_24->globalParams_0->R_0)[int(1)])) == int(0);

#line 1857
		} else {
#line 1857
			_S143 = false;

#line 1857
		}

#line 1857
		if (_S143) {
		} else {
#line 1857
			break;
		}

#line 1857
		int32_t go_5;

#line 1857
		int32_t gs_1;

#line 1857
		int32_t bt_1;

#line 1857
		int32_t vars_1;

#line 1857
		int32_t lg_1;
		if (bt_0 == int(1)) {
			if ((*(&(kernelContext_24->globalParams_0->R_0)[int(28)])) == int(0)) {
#line 1860
				go_5 = int(0);

#line 1860
				gs_1 = gs_0;

#line 1860
				vars_1 = vars_0;

#line 1860
				lg_1 = lg_0;

#line 1860
			} else {
				*(&(kernelContext_24->globalParams_0->R_0)[int(28)]) = *(&(kernelContext_24->globalParams_0->R_0)[int(28)]) - int(7);
				int32_t k_3 = *(&(kernelContext_24->globalParams_0->R_0)[int(28)]);
				for (;;) {
#line 1865
					int32_t *_S144 = (&(kernelContext_24->globalParams_0->R_0)[int(29)]);

#line 1865
					int32_t _S145 = k_3 + int(2);

#line 1865
					_S139 = kernelContext_24->globalParams_0;

#line 1865
					if ((*_S144) > (*(&(kernelContext_24->globalParams_0->CP_0)[_S145]))) {
					} else {
#line 1865
						break;
					}

#line 1866
					*(&(kernelContext_24->globalParams_0->R_0)[int(29)]) = *(&(kernelContext_24->globalParams_0->R_0)[int(29)]) - int(1);
					*(&(kernelContext_24->globalParams_0->B_0)[*(&(kernelContext_24->globalParams_0->TR_0)[*(&(kernelContext_24->globalParams_0->R_0)[int(29)])])]) = int(0);

#line 1865
				}

				*(&(kernelContext_24->globalParams_0->R_0)[int(0)]) = *(&(_S139->CP_0)[k_3 + int(3)]);
				int32_t _S146 = *(&(_S139->CP_0)[k_3 + int(4)]);
				int32_t _S147 = *(&(_S139->CP_0)[k_3 + int(5)]);

#line 1871
				int32_t _S148 = push_0(*(&(_S139->CP_0)[k_3]), *(&(_S139->CP_0)[k_3 + int(6)]), *(&(_S139->CP_0)[k_3 + int(1)]), kernelContext_24);

#line 1871
				go_5 = go_4;

#line 1871
				gs_1 = _S148;

#line 1871
				vars_1 = _S147;

#line 1871
				lg_1 = _S146;

#line 1860
			}

#line 1860
			bt_1 = int(0);

#line 1858
		} else {
#line 1875
			if (gs_0 == int(0)) {
#line 1875
				int32_t _S149 = alloc_0(int(4), kernelContext_24);

				*(&(kernelContext_24->globalParams_0->H_0)[_S149]) = int(0);
				*(&(kernelContext_24->globalParams_0->H_0)[_S149 + int(1)]) = int(0);
				*(&(kernelContext_24->globalParams_0->H_0)[_S149 + int(2)]) = vars_0;
				*(&(kernelContext_24->globalParams_0->H_0)[_S149 + int(3)]) = lg_0;
				*(&(kernelContext_24->globalParams_0->R_0)[int(12)]) = _S149;
				*(&(kernelContext_24->globalParams_0->R_0)[int(11)]) = int(1);

#line 1882
				go_5 = int(0);

#line 1882
				bt_1 = bt_0;

#line 1882
				gs_1 = gs_0;

#line 1882
				vars_1 = vars_0;

#line 1882
				lg_1 = lg_0;

#line 1875
			} else {
#line 1885
				if ((*(&(kernelContext_24->globalParams_0->R_0)[int(2)])) == int(0)) {
#line 1885
					die_0(int(2), kernelContext_24);

					return int(0);
				}
				*(&(kernelContext_24->globalParams_0->R_0)[int(2)]) = *(&(kernelContext_24->globalParams_0->R_0)[int(2)]) - int(1);
				int32_t *_S150 = (&(kernelContext_24->globalParams_0->H_0)[gs_0]);

#line 1890
				pc_4 = *_S150;
				int32_t frame_1 = *(&(kernelContext_24->globalParams_0->H_0)[gs_0 + int(1)]);
				int32_t gs_2 = *(&(kernelContext_24->globalParams_0->H_0)[gs_0 + int(2)]);
				int32_t *_S151 = (&(kernelContext_24->globalParams_0->W_0)[*_S150]);

#line 1893
				int32_t op_1 = *_S151;
				pc_4 = *_S150 + int(1);
				if ((*_S151) == int(1)) {
#line 1895
					go_5 = go_4;

#line 1895
					bt_1 = bt_0;

#line 1895
					gs_1 = gs_2;

#line 1895
					vars_1 = vars_0;

#line 1895
					lg_1 = lg_0;

#line 1895
				} else {
					if (op_1 == int(2)) {
#line 1898
						go_5 = go_4;

#line 1898
						bt_1 = int(1);

#line 1898
						gs_1 = gs_2;

#line 1898
						vars_1 = vars_0;

#line 1898
						lg_1 = lg_0;

#line 1898
					} else {
#line 1898
						bool _S152;

						if (op_1 == int(3)) {
#line 1901
							_S152 = true;

#line 1901
						} else {
#line 1901
							_S152 = op_1 == int(4);

#line 1901
						}

#line 1901
						if (_S152) {
#line 1901
							int32_t _S153 = inst_0(&pc_4, frame_1, kernelContext_24);

#line 1901
							int32_t _S154 = inst_0(&pc_4, frame_1, kernelContext_24);

							int32_t _S155 = *(&(kernelContext_24->globalParams_0->R_0)[int(29)]);

#line 1904
							int32_t _S156 = unify_0(_S153, _S154, &s0_1, kernelContext_24);

							if (op_1 == int(4)) {
#line 1907
								for (;;) {
#line 1907
									if ((*(&(kernelContext_24->globalParams_0->R_0)[int(29)])) > _S155) {
									} else {
#line 1907
										break;
									}

#line 1908
									*(&(kernelContext_24->globalParams_0->R_0)[int(29)]) = *(&(kernelContext_24->globalParams_0->R_0)[int(29)]) - int(1);
									*(&(kernelContext_24->globalParams_0->B_0)[*(&(kernelContext_24->globalParams_0->TR_0)[*(&(kernelContext_24->globalParams_0->R_0)[int(29)])])]) = int(0);

#line 1907
								}

								if (_S156 == int(1)) {
#line 1911
									bt_1 = int(1);

#line 1911
								} else {
#line 1911
									bt_1 = bt_0;

#line 1911
								}

#line 1906
							} else {
#line 1915
								if (_S156 == int(0)) {
#line 1915
									bt_1 = int(1);

#line 1915
								} else {
#line 1915
									bt_1 = bt_0;

#line 1915
								}

#line 1906
							}

#line 1906
							go_5 = go_4;

#line 1906
							gs_1 = gs_2;

#line 1906
							vars_1 = vars_0;

#line 1906
							lg_1 = lg_0;

#line 1901
						} else {
#line 1920
							if (op_1 == int(5)) {
#line 1921
								int32_t g2_0 = pc_4 + int(1) + *(&(kernelContext_24->globalParams_0->W_0)[pc_4]);
								int32_t _S157 = pc_4 + int(1);

#line 1922
								pc_4 = _S157;

#line 1922
								int32_t _S158 = push_0(g2_0, frame_1, gs_2, kernelContext_24);

#line 1922
								int32_t _S159 = push_0(_S157, frame_1, _S158, kernelContext_24);

#line 1922
								go_5 = go_4;

#line 1922
								bt_1 = bt_0;

#line 1922
								gs_1 = _S159;

#line 1922
								vars_1 = vars_0;

#line 1922
								lg_1 = lg_0;

#line 1920
							} else {
#line 1920
								bool _S160;

#line 1925
								if (op_1 == int(6)) {
#line 1926
									int32_t g2_1 = pc_4 + int(1) + *(&(kernelContext_24->globalParams_0->W_0)[pc_4]);
									int32_t _S161 = pc_4 + int(1);

#line 1927
									pc_4 = _S161;

#line 1927
									int32_t _S162 = viable_0(_S161, frame_1, kernelContext_24);

#line 1927
									int32_t _S163 = viable_0(g2_1, frame_1, kernelContext_24);

									bool _S164 = _S162 == int(0);

#line 1930
									if (_S164) {
#line 1930
										_S160 = _S163 == int(0);

#line 1930
									} else {
#line 1930
										_S160 = false;

#line 1930
									}

#line 1930
									if (_S160) {
#line 1930
										bt_1 = int(1);

#line 1930
										gs_1 = gs_2;

#line 1930
									} else {
										if (_S163 == int(0)) {
#line 1933
											int32_t _S165 = push_0(pc_4, frame_1, gs_2, kernelContext_24);

#line 1933
											bt_1 = _S165;

#line 1933
										} else {
											if (_S164) {
#line 1936
												int32_t _S166 = push_0(g2_1, frame_1, gs_2, kernelContext_24);

#line 1936
												bt_1 = _S166;

#line 1936
											} else {
												if ((*(&(kernelContext_24->globalParams_0->R_0)[int(28)]) + int(7)) > (*(&(kernelContext_24->globalParams_0->R_0)[int(32)]))) {
#line 1939
													die_0(int(1), kernelContext_24);

													return int(0);
												}
												*(&(kernelContext_24->globalParams_0->CP_0)[*(&(kernelContext_24->globalParams_0->R_0)[int(28)])]) = g2_1;
												*(&(kernelContext_24->globalParams_0->CP_0)[*(&(kernelContext_24->globalParams_0->R_0)[int(28)]) + int(1)]) = gs_2;
												*(&(kernelContext_24->globalParams_0->CP_0)[*(&(kernelContext_24->globalParams_0->R_0)[int(28)]) + int(2)]) = *(&(kernelContext_24->globalParams_0->R_0)[int(29)]);
												*(&(kernelContext_24->globalParams_0->CP_0)[*(&(kernelContext_24->globalParams_0->R_0)[int(28)]) + int(3)]) = *(&(kernelContext_24->globalParams_0->R_0)[int(0)]);
												*(&(kernelContext_24->globalParams_0->CP_0)[*(&(kernelContext_24->globalParams_0->R_0)[int(28)]) + int(4)]) = lg_0;
												*(&(kernelContext_24->globalParams_0->CP_0)[*(&(kernelContext_24->globalParams_0->R_0)[int(28)]) + int(5)]) = vars_0;
												*(&(kernelContext_24->globalParams_0->CP_0)[*(&(kernelContext_24->globalParams_0->R_0)[int(28)]) + int(6)]) = frame_1;
												*(&(kernelContext_24->globalParams_0->R_0)[int(28)]) = *(&(kernelContext_24->globalParams_0->R_0)[int(28)]) + int(7);

#line 1950
												int32_t _S167 = push_0(pc_4, frame_1, gs_2, kernelContext_24);

#line 1950
												bt_1 = _S167;

#line 1936
											}

#line 1933
										}

#line 1848
										int32_t _S168 = bt_1;

#line 1848
										bt_1 = bt_0;

#line 1848
										gs_1 = _S168;

#line 1930
									}

#line 1930
									go_5 = go_4;

#line 1930
									vars_1 = vars_0;

#line 1930
									lg_1 = lg_0;

#line 1925
								} else {
#line 1956
									if (op_1 == int(7)) {
#line 1957
										int32_t *_S169 = (&(kernelContext_24->globalParams_0->W_0)[pc_4]);
										int32_t _S170 = *(&(kernelContext_24->globalParams_0->W_0)[pc_4 + int(1)]);
										pc_4 = pc_4 + int(2);
										int32_t base_0 = int(5) + int(3) * *_S169;

										int32_t ns_0 = *(&(kernelContext_24->globalParams_0->W_0)[base_0 + int(1)]);
										if ((*(&(kernelContext_24->globalParams_0->W_0)[base_0])) < int(0)) {
#line 1963
											_S160 = true;

#line 1963
										} else {
#line 1963
											_S160 = (*(&(kernelContext_24->globalParams_0->R_0)[int(28)])) > int(0);

#line 1963
										}

#line 1963
										if (_S160) {
#line 1964
											*(&(kernelContext_24->globalParams_0->R_0)[int(11)]) = int(2);

#line 1964
											go_5 = int(0);

#line 1964
											bt_1 = gs_2;

#line 1964
											vars_1 = vars_0;

#line 1964
											gs_1 = lg_0;

#line 1963
										} else {
#line 1963
											int32_t _S171 = alloc_0(ns_0 + int(1), kernelContext_24);

#line 1968
											*(&(kernelContext_24->globalParams_0->H_0)[_S171]) = ns_0;
											int32_t f_1 = _S171 + int(1);

#line 1969
											go_5 = int(0);

											for (;;) {
#line 1971
												bool _S172;

#line 1971
												if (go_5 < _S170) {
#line 1971
													_S172 = (*(&(kernelContext_24->globalParams_0->R_0)[int(1)])) == int(0);

#line 1971
												} else {
#line 1971
													_S172 = false;

#line 1971
												}

#line 1971
												if (_S172) {
												} else {
#line 1971
													break;
												}

#line 1971
												int32_t _S173 = inst_0(&pc_4, frame_1, kernelContext_24);

												*(&(kernelContext_24->globalParams_0->H_0)[f_1 + go_5]) = _S173;

#line 1973
												go_5 = go_5 + int(1);

#line 1971
											}

#line 1971
											gs_1 = go_5;

#line 1976
											for (;;) {
#line 1976
												bool _S174;

#line 1976
												if (gs_1 < ns_0) {
#line 1976
													_S174 = (*(&(kernelContext_24->globalParams_0->R_0)[int(1)])) == int(0);

#line 1976
												} else {
#line 1976
													_S174 = false;

#line 1976
												}

#line 1976
												if (_S174) {
												} else {
#line 1976
													break;
												}

#line 1976
												int32_t _S175 = mk_0(int(1), kernelContext_24);

												*(&(kernelContext_24->globalParams_0->H_0)[_S175 + int(1)]) = *(&(kernelContext_24->globalParams_0->R_0)[int(37)]);
												*(&(kernelContext_24->globalParams_0->R_0)[int(37)]) = *(&(kernelContext_24->globalParams_0->R_0)[int(37)]) + int(1);
												*(&(kernelContext_24->globalParams_0->H_0)[f_1 + gs_1]) = _S175;

#line 1980
												gs_1 = gs_1 + int(1);

#line 1976
											}

#line 1976
											int32_t _S176 = push_0(*(&(kernelContext_24->globalParams_0->W_0)[base_0 + int(2)]), f_1, gs_2, kernelContext_24);

#line 1976
											bool _S177;

#line 1984
											if ((*(&(kernelContext_24->globalParams_0->R_0)[int(0)]) - *(&(kernelContext_24->globalParams_0->R_0)[int(36)])) > (*(&(kernelContext_24->globalParams_0->R_0)[int(38)]))) {
#line 1984
												_S177 = true;

#line 1984
											} else {
#line 1984
												_S177 = (int(2) * *(&(kernelContext_24->globalParams_0->R_0)[int(37)])) > (*(&(kernelContext_24->globalParams_0->R_0)[int(22)]));

#line 1984
											}

#line 1984
											bool _S178;

#line 1984
											if (_S177) {
#line 1984
												_S178 = true;

#line 1984
											} else {
#line 1984
												_S178 = (int(2) * *(&(kernelContext_24->globalParams_0->R_0)[int(29)])) > (*(&(kernelContext_24->globalParams_0->R_0)[int(33)]));

#line 1984
											}

#line 1984
											bool _S179;

#line 1984
											if (_S178) {
#line 1984
												_S179 = ((*(&(kernelContext_24->globalParams_0->R_0)[int(14)])) & int(8)) == int(0);

#line 1984
											} else {
#line 1984
												_S179 = false;

#line 1984
											}

#line 1984
											if (_S179) {
#line 1985
												*(&(kernelContext_24->globalParams_0->R_0)[int(25)]) = _S176;
												*(&(kernelContext_24->globalParams_0->R_0)[int(26)]) = lg_0;
												*(&(kernelContext_24->globalParams_0->R_0)[int(27)]) = vars_0;

#line 1987
												gc_0(kernelContext_24);

												int32_t *_S180 = (&(kernelContext_24->globalParams_0->R_0)[int(26)]);
												int32_t *_S181 = (&(kernelContext_24->globalParams_0->R_0)[int(27)]);

#line 1991
												bt_1 = *(&(kernelContext_24->globalParams_0->R_0)[int(25)]);

#line 1991
												vars_1 = *_S181;

#line 1991
												lg_1 = *_S180;

#line 1984
											} else {
#line 1984
												bt_1 = _S176;

#line 1984
												vars_1 = vars_0;

#line 1984
												lg_1 = lg_0;

#line 1984
											}

#line 1984
											go_5 = go_4;

#line 1984
											gs_1 = lg_1;

#line 1963
										}

#line 1848
										int32_t _S182 = bt_1;
										int32_t _S183 = gs_1;

#line 1849
										bt_1 = bt_0;

#line 1849
										gs_1 = _S182;

#line 1849
										lg_1 = _S183;

#line 1956
									} else {
#line 1995
										if (op_1 == int(8)) {
#line 1996
											int32_t aop_1 = *(&(kernelContext_24->globalParams_0->W_0)[pc_4]);
											pc_4 = pc_4 + int(1);

#line 1997
											int32_t _S184 = inst_0(&pc_4, frame_1, kernelContext_24);

#line 1997
											int32_t _S185 = walk_0(_S184, int(0), kernelContext_24);

#line 1997
											int32_t _S186 = inst_0(&pc_4, frame_1, kernelContext_24);

#line 1997
											int32_t _S187 = walk_0(_S186, int(0), kernelContext_24);

#line 1997
											int32_t _S188 = inst_0(&pc_4, frame_1, kernelContext_24);

#line 1997
											int32_t _S189 = arith_0(aop_1, _S185, _S187, kernelContext_24);

#line 2002
											if (_S189 == int(0)) {
#line 2002
												bt_1 = int(1);

#line 2002
											} else {
#line 2002
												int32_t _S190 = unify_0(_S188, _S189, &s0_1, kernelContext_24);

												if (_S190 == int(0)) {
#line 2006
													bt_1 = int(1);

#line 2006
												} else {
#line 2006
													bt_1 = bt_0;

#line 2006
												}

#line 2002
											}

#line 2002
											go_5 = vars_0;

#line 2002
											gs_1 = lg_0;

#line 1995
										} else {
#line 2011
											if (op_1 == int(9)) {
#line 2011
												int32_t _S191 = alloc_0(int(4), kernelContext_24);

												*(&(kernelContext_24->globalParams_0->H_0)[_S191]) = *(&(kernelContext_24->globalParams_0->W_0)[pc_4]);
												int32_t _S192 = _S191 + int(1);

#line 2014
												*(&(kernelContext_24->globalParams_0->H_0)[_S192]) = *(&(kernelContext_24->globalParams_0->W_0)[pc_4 + int(1)]);
												pc_4 = pc_4 + int(2);
												int32_t *_S193 = (&(kernelContext_24->globalParams_0->H_0)[_S192]);

#line 2016
												int32_t n_2 = *_S193;

#line 2016
												int32_t _S194 = alloc_0(*_S193 + int(1), kernelContext_24);

												*(&(kernelContext_24->globalParams_0->H_0)[_S191 + int(2)]) = _S194;

#line 2018
												go_5 = int(0);

												for (;;) {
#line 2020
													if (go_5 < n_2) {
#line 2020
														_S160 = (*(&(kernelContext_24->globalParams_0->R_0)[int(1)])) == int(0);

#line 2020
													} else {
#line 2020
														_S160 = false;

#line 2020
													}

#line 2020
													if (_S160) {
													} else {
#line 2020
														break;
													}

#line 2020
													int32_t _S195 = inst_0(&pc_4, frame_1, kernelContext_24);

													*(&(kernelContext_24->globalParams_0->H_0)[_S194 + go_5]) = _S195;

#line 2022
													go_5 = go_5 + int(1);

#line 2020
												}

#line 2025
												*(&(kernelContext_24->globalParams_0->H_0)[_S191 + int(3)]) = lg_0;

#line 2025
												bt_1 = bt_0;

#line 2025
												go_5 = vars_0;

#line 2025
												gs_1 = _S191;

#line 2011
											} else {
#line 2028
												if (op_1 == int(10)) {
#line 2028
													int32_t _S196 = alloc_0(int(3), kernelContext_24);

													*(&(kernelContext_24->globalParams_0->H_0)[_S196]) = *(&(kernelContext_24->globalParams_0->W_0)[pc_4]);
													pc_4 = pc_4 + int(1);

#line 2031
													int32_t _S197 = inst_0(&pc_4, frame_1, kernelContext_24);

													int32_t *_S198 = (&(kernelContext_24->globalParams_0->H_0)[_S196 + int(1)]);

#line 2033
													int32_t _S199 = walk_0(_S197, int(0), kernelContext_24);

#line 2033
													*_S198 = _S199;
													*(&(kernelContext_24->globalParams_0->H_0)[_S196 + int(2)]) = vars_0;

#line 2034
													bt_1 = bt_0;

#line 2034
													go_5 = _S196;

#line 2028
												} else {
#line 2037
													if (op_1 == int(11)) {
#line 2038
														int32_t _S200 = *(&(kernelContext_24->globalParams_0->W_0)[pc_4]);
														pc_4 = pc_4 + int(1);

#line 2039
														int32_t _S201 = inst_0(&pc_4, frame_1, kernelContext_24);

#line 2039
														go_5 = vars_0;

														for (;;) {
#line 2042
															bool _S202 = go_5 != int(0);

#line 2042
															_S138 = _S202;

#line 2042
															if (_S202) {
#line 2042
																_S160 = (*(&(kernelContext_24->globalParams_0->H_0)[go_5])) != _S200;

#line 2042
															} else {
#line 2042
																_S160 = false;

#line 2042
															}

#line 2042
															if (_S160) {
															} else {
#line 2042
																break;
															}

#line 2042
															go_5 = *(&(kernelContext_24->globalParams_0->H_0)[go_5 + int(2)]);

#line 2042
														}

														if (_S138) {
#line 2046
															gs_1 = *(&(kernelContext_24->globalParams_0->H_0)[go_5 + int(1)]);

#line 2046
														} else {
#line 2046
															gs_1 = int(16);

#line 2046
														}

#line 2046
														int32_t _S203 = unify_0(_S201, gs_1, &s0_1, kernelContext_24);

														if (_S203 == int(0)) {
#line 2050
															bt_1 = int(1);

#line 2050
														} else {
#line 2050
															bt_1 = bt_0;

#line 2050
														}

#line 2037
													} else {
#line 2037
														die_0(int(3), kernelContext_24);

#line 2055
														return int(0);
													}

#line 2055
													go_5 = vars_0;

#line 2028
												}

#line 2028
												gs_1 = lg_0;

#line 2011
											}

#line 1995
										}

#line 1850
										int32_t _S204 = go_5;

#line 1849
										int32_t _S205 = gs_1;

#line 1849
										go_5 = go_4;

#line 1849
										gs_1 = gs_2;

#line 1849
										vars_1 = _S204;

#line 1849
										lg_1 = _S205;

#line 1956
									}

#line 1925
								}

#line 1920
							}

#line 1901
						}

#line 1898
					}

#line 1895
				}

#line 1875
			}

#line 1858
		}

#line 1858
		go_4 = go_5;

#line 1858
		bt_0 = bt_1;

#line 1858
		gs_0 = gs_1;

#line 1858
		vars_0 = vars_1;

#line 1858
		lg_0 = lg_1;

#line 1857
	}

#line 2069
	if ((*(&(kernelContext_24->globalParams_0->R_0)[int(11)])) == int(2)) {
#line 2070
		for (;;) {
#line 2070
			if ((*(&(kernelContext_24->globalParams_0->R_0)[int(29)])) > int(0)) {
			} else {
#line 2070
				break;
			}

#line 2071
			*(&(kernelContext_24->globalParams_0->R_0)[int(29)]) = *(&(kernelContext_24->globalParams_0->R_0)[int(29)]) - int(1);
			*(&(kernelContext_24->globalParams_0->B_0)[*(&(kernelContext_24->globalParams_0->TR_0)[*(&(kernelContext_24->globalParams_0->R_0)[int(29)])])]) = int(0);

#line 2070
		}

		*(&(kernelContext_24->globalParams_0->R_0)[int(28)]) = int(0);
		*(&(kernelContext_24->globalParams_0->R_0)[int(24)]) = int(0);
		*(&(kernelContext_24->globalParams_0->R_0)[int(0)]) = *(&(kernelContext_24->globalParams_0->R_0)[int(36)]);

#line 2069
	}

#line 2078
	*(&(kernelContext_24->globalParams_0->R_0)[int(25)]) = gs_0;
	*(&(kernelContext_24->globalParams_0->R_0)[int(26)]) = lg_0;
	*(&(kernelContext_24->globalParams_0->R_0)[int(27)]) = vars_0;
	return int(0);
}

#line 378
static int32_t ssz_0(int32_t k_4) {
#line 378
	int32_t _S206;
	if (k_4 == int(7)) {
#line 379
		_S206 = int(10);

#line 379
	} else {
#line 379
		if (k_4 == int(8)) {
#line 379
			_S206 = int(8);

#line 379
		} else {
#line 379
			if (k_4 == int(9)) {
#line 379
				_S206 = int(7);

#line 379
			} else {
#line 379
				if (k_4 == int(6)) {
#line 379
					_S206 = int(6);

#line 379
				} else {
#line 379
					if (k_4 == int(3)) {
#line 379
						_S206 = int(3);

#line 379
					} else {
#line 379
						_S206 = int(4);

#line 379
					}

#line 379
				}

#line 379
			}

#line 379
		}

#line 379
	}

#line 379
	return _S206;
}

static int32_t sn_0(int32_t kind_1, KernelContext_0 *kernelContext_25) {
#line 383
	int32_t z_0 = ssz_0(kind_1);

#line 383
	int32_t _S207 = alloc_0(z_0, kernelContext_25);

#line 383
	int32_t i_7 = int(0);

	for (;;) {
#line 386
		if (i_7 < z_0) {
		} else {
#line 386
			break;
		}

#line 387
		*(&(kernelContext_25->globalParams_0->H_0)[_S207 + i_7]) = int(0);

#line 387
		i_7 = i_7 + int(1);

#line 386
	}

	*(&(kernelContext_25->globalParams_0->H_0)[_S207]) = kind_1;
	return _S207;
}

#line 471
static int32_t imm_0(int32_t a_4, KernelContext_0 *kernelContext_26) {
#line 471
	int32_t _S208 = sn_0(int(3), kernelContext_26);

	*(&(kernelContext_26->globalParams_0->H_0)[_S208 + int(2)]) = a_4;
	return _S208;
}

static int32_t dup_state_0(int32_t st_0, KernelContext_0 *kernelContext_27) {
#line 477
	int32_t _S209 = alloc_0(int(4), kernelContext_27);

#line 477
	cp_0(_S209, st_0, int(4), kernelContext_27);

	return _S209;
}

#line 401
static int32_t ground_0(int32_t t0_3, int32_t base_1, KernelContext_0 *kernelContext_28) {
#line 401
	int32_t sp_17;
	if ((*(&(kernelContext_28->globalParams_0->H_0)[t0_3])) != int(7)) {
#line 403
		if ((*(&(kernelContext_28->globalParams_0->H_0)[t0_3])) == int(1)) {
#line 403
			sp_17 = int(2);

#line 403
		} else {
#line 403
			sp_17 = int(1);

#line 403
		}

#line 403
		return sp_17;
	}
	int32_t _S210 = t0_3 + int(1);

#line 405
	if ((*(&(kernelContext_28->globalParams_0->H_0)[_S210])) != int(0)) {
#line 406
		return *(&(kernelContext_28->globalParams_0->H_0)[_S210]);
	}

	*(&(kernelContext_28->globalParams_0->S_0)[base_1]) = t0_3;

#line 409
	sp_17 = base_1 + int(1);

	for (;;) {
#line 411
		bool _S211;

#line 411
		if (sp_17 > base_1) {
#line 411
			_S211 = (*(&(kernelContext_28->globalParams_0->R_0)[int(1)])) == int(0);

#line 411
		} else {
#line 411
			_S211 = false;

#line 411
		}

#line 411
		if (_S211) {
		} else {
#line 411
			break;
		}

#line 412
		int32_t _S212 = sp_17 - int(1);

#line 412
		int32_t *_S213 = (&(kernelContext_28->globalParams_0->S_0)[_S212]);

#line 412
		int32_t t_7 = *_S213;
		int32_t _S214 = *_S213 + int(2);

#line 413
		int32_t a_5;

#line 413
		if ((*(&(kernelContext_28->globalParams_0->H_0)[*(&(kernelContext_28->globalParams_0->H_0)[_S214])])) == int(7)) {
#line 413
			a_5 = *(&(kernelContext_28->globalParams_0->H_0)[*(&(kernelContext_28->globalParams_0->H_0)[_S214]) + int(1)]);

#line 413
		} else {
#line 413
			if ((*(&(kernelContext_28->globalParams_0->H_0)[*(&(kernelContext_28->globalParams_0->H_0)[_S214])])) == int(1)) {
#line 413
				a_5 = int(2);

#line 413
			} else {
#line 413
				a_5 = int(1);

#line 413
			}

#line 413
		}
		int32_t _S215 = t_7 + int(3);

#line 414
		int32_t b_3;

#line 414
		if ((*(&(kernelContext_28->globalParams_0->H_0)[*(&(kernelContext_28->globalParams_0->H_0)[_S215])])) == int(7)) {
#line 414
			b_3 = *(&(kernelContext_28->globalParams_0->H_0)[*(&(kernelContext_28->globalParams_0->H_0)[_S215]) + int(1)]);

#line 414
		} else {
#line 414
			if ((*(&(kernelContext_28->globalParams_0->H_0)[*(&(kernelContext_28->globalParams_0->H_0)[_S215])])) == int(1)) {
#line 414
				b_3 = int(2);

#line 414
			} else {
#line 414
				b_3 = int(1);

#line 414
			}

#line 414
		}

#line 414
		bool _S216;
		if (a_5 == int(2)) {
#line 415
			_S216 = true;

#line 415
		} else {
#line 415
			_S216 = b_3 == int(2);

#line 415
		}

#line 415
		int32_t sp_18;

#line 415
		if (_S216) {
#line 416
			*(&(kernelContext_28->globalParams_0->H_0)[t_7 + int(1)]) = int(2);

#line 416
			sp_18 = _S212;

#line 415
		} else {
#line 415
			bool _S217;

			if (a_5 == int(1)) {
#line 419
				_S217 = b_3 == int(1);

#line 419
			} else {
#line 419
				_S217 = false;

#line 419
			}

#line 419
			if (_S217) {
#line 420
				*(&(kernelContext_28->globalParams_0->H_0)[t_7 + int(1)]) = int(1);

#line 420
				sp_18 = _S212;

#line 419
			} else {
				if ((sp_17 + int(2)) > (*(&(kernelContext_28->globalParams_0->R_0)[int(16)]))) {
#line 423
					die_0(int(1), kernelContext_28);

					return int(2);
				}
				if (a_5 == int(0)) {
#line 428
					*(&(kernelContext_28->globalParams_0->S_0)[sp_17]) = *(&(kernelContext_28->globalParams_0->H_0)[_S214]);

#line 428
					sp_18 = sp_17 + int(1);

#line 427
				} else {
#line 427
					sp_18 = sp_17;

#line 427
				}

#line 427
				int32_t sp_19;

				if (b_3 == int(0)) {
#line 432
					*(&(kernelContext_28->globalParams_0->S_0)[sp_18]) = *(&(kernelContext_28->globalParams_0->H_0)[_S215]);

#line 432
					sp_19 = sp_18 + int(1);

#line 431
				} else {
#line 431
					sp_19 = sp_18;

#line 431
				}

#line 431
				sp_18 = sp_19;

#line 419
			}

#line 415
		}

#line 415
		sp_17 = sp_18;

#line 411
	}

#line 438
	return *(&(kernelContext_28->globalParams_0->H_0)[_S210]);
}

#line 653
static int32_t copy_term_0(int32_t t0_4, int32_t s_5, int32_t st_1, int32_t store_0, KernelContext_0 *kernelContext_29) {
#line 653
	GlobalParams_0 *_S218;

	*(&(kernelContext_29->globalParams_0->S_0)[int(0)]) = int(8);
	*(&(kernelContext_29->globalParams_0->S_0)[int(1)]) = t0_4;

#line 656
	int32_t sp_20 = int(1);
	for (;;) {
#line 657
		bool _S219;

#line 657
		if (sp_20 > int(0)) {
#line 657
			_S219 = (*(&(kernelContext_29->globalParams_0->R_0)[int(1)])) == int(0);

#line 657
		} else {
#line 657
			_S219 = false;

#line 657
		}

#line 657
		if (_S219) {
		} else {
#line 657
			break;
		}

#line 658
		int32_t sp_21 = sp_20 - int(1);
		int32_t _S220 = int(2) * sp_21;

#line 659
		int32_t hole_2 = *(&(kernelContext_29->globalParams_0->S_0)[_S220]);
		int32_t _S221 = _S220 + int(1);

#line 660
		int32_t _S222 = walk_0(*(&(kernelContext_29->globalParams_0->S_0)[_S221]), s_5, kernelContext_29);

#line 660
		int32_t r_5;

#line 660
		int32_t sp_22;

#line 660
		bool _S223;

		if ((*(&(kernelContext_29->globalParams_0->H_0)[_S222])) == int(1)) {
#line 662
			r_5 = int(0);

#line 662
			sp_22 = int(0);

#line 662
			int32_t r_6 = _S222;

			for (;;) {
#line 665
				_S218 = kernelContext_29->globalParams_0;

#line 665
				if (r_5 < (*(&(kernelContext_29->globalParams_0->R_0)[int(6)]))) {
#line 665
					_S223 = sp_22 == int(0);

#line 665
				} else {
#line 665
					_S223 = false;

#line 665
				}

#line 665
				if (_S223) {
				} else {
#line 665
					break;
				}

#line 666
				int32_t _S224 = int(2) * r_5;

#line 666
				if ((*(&(kernelContext_29->globalParams_0->MP_0)[_S224])) == _S222) {
#line 667
					int32_t *_S225 = (&(kernelContext_29->globalParams_0->MP_0)[_S224 + int(1)]);

#line 667
					sp_22 = int(1);

#line 667
					r_6 = *_S225;

#line 666
				}

#line 666
				r_5 = r_5 + int(1);

#line 665
			}

#line 665
			int32_t r_7;

#line 672
			if (sp_22 == int(0)) {
#line 673
				if ((int(2) * *(&(_S218->R_0)[int(6)]) + int(2)) > (*(&(_S218->R_0)[int(20)]))) {
#line 673
					die_0(int(1), kernelContext_29);

					return int(16);
				}

#line 675
				int32_t _S226 = mk_0(int(1), kernelContext_29);

				if (store_0 != int(0)) {
#line 679
					*(&(kernelContext_29->globalParams_0->H_0)[_S226 + int(1)]) = int32_t(uint32_t(*(&(_S218->R_0)[int(6)])) | 2147483648U);

#line 678
				} else {
					int32_t _S227 = st_1 + int(1);

#line 681
					*(&(kernelContext_29->globalParams_0->H_0)[_S226 + int(1)]) = *(&(kernelContext_29->globalParams_0->H_0)[_S227]);
					*(&(kernelContext_29->globalParams_0->H_0)[_S227]) = *(&(kernelContext_29->globalParams_0->H_0)[_S227]) + int(1);

#line 678
				}

#line 684
				*(&(kernelContext_29->globalParams_0->MP_0)[int(2) * *(&(_S218->R_0)[int(6)])]) = _S222;
				*(&(kernelContext_29->globalParams_0->MP_0)[int(2) * *(&(_S218->R_0)[int(6)]) + int(1)]) = _S226;
				*(&(_S218->R_0)[int(6)]) = *(&(_S218->R_0)[int(6)]) + int(1);

#line 686
				r_7 = _S226;

#line 672
			} else {
#line 672
				r_7 = r_6;

#line 672
			}

#line 672
			r_5 = r_7;

#line 672
			sp_22 = sp_21;

#line 662
		} else {
#line 690
			if ((*(&(kernelContext_29->globalParams_0->H_0)[_S222])) == int(7)) {
#line 690
				int32_t _S228 = ground_0(_S222, _S220 + int(4), kernelContext_29);

#line 690
				_S223 = _S228 == int(1);

#line 690
			} else {
#line 690
				_S223 = false;

#line 690
			}

#line 690
			if (_S223) {
#line 690
				r_5 = _S222;

#line 690
				sp_22 = sp_21;

#line 690
			} else {
				if ((*(&(kernelContext_29->globalParams_0->H_0)[_S222])) == int(7)) {
#line 694
					if ((_S220 + int(4)) > (*(&(kernelContext_29->globalParams_0->R_0)[int(16)]))) {
#line 694
						die_0(int(1), kernelContext_29);

						return int(16);
					}

#line 696
					int32_t _S229 = mk_0(int(7), kernelContext_29);

					*(&(kernelContext_29->globalParams_0->S_0)[_S220]) = _S229 + int(3);
					*(&(kernelContext_29->globalParams_0->S_0)[_S221]) = *(&(kernelContext_29->globalParams_0->H_0)[_S222 + int(3)]);
					*(&(kernelContext_29->globalParams_0->S_0)[_S220 + int(2)]) = _S229 + int(2);
					*(&(kernelContext_29->globalParams_0->S_0)[_S220 + int(3)]) = *(&(kernelContext_29->globalParams_0->H_0)[_S222 + int(2)]);
					int32_t _S230 = sp_21 + int(2);

#line 704
					r_5 = _S229;

#line 704
					sp_22 = _S230;

#line 693
				} else {
#line 693
					r_5 = _S222;

#line 693
					sp_22 = sp_21;

#line 693
				}

#line 690
			}

#line 662
		}

#line 708
		*(&(kernelContext_29->globalParams_0->H_0)[hole_2]) = r_5;

#line 708
		sp_20 = sp_22;

#line 657
	}

#line 710
	return *(&(kernelContext_29->globalParams_0->H_0)[int(8)]);
}

#line 394
static int32_t clone_0(int32_t src_1, KernelContext_0 *kernelContext_30) {
#line 395
	int32_t z_1 = ssz_0(*(&(kernelContext_30->globalParams_0->H_0)[src_1]));

#line 395
	int32_t _S231 = alloc_0(z_1, kernelContext_30);

#line 395
	cp_0(_S231, src_1, z_1, kernelContext_30);

	return _S231;
}

#line 862
static int32_t wait1_0(int32_t e_0, int32_t seen_1, int32_t f_2, KernelContext_0 *kernelContext_31) {
#line 862
	int32_t _S232 = sn_0(int(7), kernelContext_31);

#line 862
	int32_t _S233 = alloc_0(int(1), kernelContext_31);

	*(&(kernelContext_31->globalParams_0->H_0)[_S232 + int(8)]) = _S233;
	*(&(kernelContext_31->globalParams_0->H_0)[_S232 + int(9)]) = int(1);

#line 866
	int32_t _S234 = alloc_0(int(3), kernelContext_31);

	*(&(kernelContext_31->globalParams_0->H_0)[_S234]) = e_0;
	*(&(kernelContext_31->globalParams_0->H_0)[_S234 + int(1)]) = seen_1;
	*(&(kernelContext_31->globalParams_0->H_0)[_S234 + int(2)]) = f_2;
	*(&(kernelContext_31->globalParams_0->H_0)[_S233]) = _S234;
	return _S232;
}

#line 489
static void kput_0(int32_t x_4, KernelContext_0 *kernelContext_32) {
#line 490
	if ((*(&(kernelContext_32->globalParams_0->R_0)[int(4)])) > (*(&(kernelContext_32->globalParams_0->R_0)[int(19)]) - int(1))) {
#line 490
		die_0(int(1), kernelContext_32);

		return;
	}
	*(&(kernelContext_32->globalParams_0->K_0)[*(&(kernelContext_32->globalParams_0->R_0)[int(4)])]) = x_4;
	*(&(kernelContext_32->globalParams_0->R_0)[int(4)]) = *(&(kernelContext_32->globalParams_0->R_0)[int(4)]) + int(1);
	return;
}

#line 498
static void key_term_0(int32_t t0_5, int32_t s_6, KernelContext_0 *kernelContext_33) {
#line 498
	GlobalParams_0 *_S235;

	*(&(kernelContext_33->globalParams_0->S_0)[int(0)]) = t0_5;

#line 500
	int32_t sp_23 = int(1);
	for (;;) {
#line 501
		bool _S236;

#line 501
		if (sp_23 > int(0)) {
#line 501
			_S236 = (*(&(kernelContext_33->globalParams_0->R_0)[int(1)])) == int(0);

#line 501
		} else {
#line 501
			_S236 = false;

#line 501
		}

#line 501
		if (_S236) {
		} else {
#line 501
			break;
		}

#line 502
		int32_t sp_24 = sp_23 - int(1);

#line 502
		int32_t _S237 = walk_0(*(&(kernelContext_33->globalParams_0->S_0)[sp_24]), s_6, kernelContext_33);

		int32_t *_S238 = (&(kernelContext_33->globalParams_0->H_0)[_S237]);

#line 504
		int32_t tag_1 = *_S238;

#line 504
		kput_0(*_S238, kernelContext_33);

#line 504
		int32_t sp_25;

#line 504
		bool _S239;

#line 504
		bool _S240;

		if (tag_1 == int(1)) {
#line 506
			sp_25 = int(0);

			for (;;) {
#line 508
				_S235 = kernelContext_33->globalParams_0;

#line 508
				if (sp_25 < (*(&(kernelContext_33->globalParams_0->R_0)[int(5)]))) {
#line 508
					_S239 = sp_25 < int(1024);

#line 508
				} else {
#line 508
					_S239 = false;

#line 508
				}

#line 508
				if (_S239) {
#line 508
					_S240 = (*(&(kernelContext_33->globalParams_0->KV_0)[sp_25])) != _S237;

#line 508
				} else {
#line 508
					_S240 = false;

#line 508
				}

#line 508
				if (_S240) {
				} else {
#line 508
					break;
				}

#line 508
				sp_25 = sp_25 + int(1);

#line 508
			}

			if (sp_25 == (*(&(_S235->R_0)[int(5)]))) {
#line 512
				if (sp_25 < int(1024)) {
#line 513
					*(&(kernelContext_33->globalParams_0->KV_0)[sp_25]) = _S237;

#line 512
				}

				*(&(_S235->R_0)[int(5)]) = *(&(_S235->R_0)[int(5)]) + int(1);

#line 511
			}

#line 511
			kput_0(sp_25, kernelContext_33);

#line 511
			sp_25 = sp_24;

#line 506
		} else {
#line 519
			if (tag_1 == int(2)) {
#line 519
				_S239 = true;

#line 519
			} else {
#line 519
				_S239 = tag_1 == int(3);

#line 519
			}

#line 519
			if (_S239) {
#line 519
				kput_0(*(&(kernelContext_33->globalParams_0->H_0)[_S237 + int(2)]), kernelContext_33);

#line 519
				kput_0(*(&(kernelContext_33->globalParams_0->H_0)[_S237 + int(3)]), kernelContext_33);

#line 519
				sp_25 = sp_24;

#line 519
			} else {
				if (tag_1 == int(4)) {
#line 523
					_S240 = true;

#line 523
				} else {
#line 523
					_S240 = tag_1 == int(5);

#line 523
				}

#line 523
				if (_S240) {
#line 523
					kput_0(*(&(kernelContext_33->globalParams_0->H_0)[_S237 + int(1)]), kernelContext_33);

#line 523
					sp_25 = sp_24;

#line 523
				} else {
					if (tag_1 == int(7)) {
#line 527
						int32_t _S241 = sp_24 + int(2);

#line 527
						if (_S241 > (*(&(kernelContext_33->globalParams_0->R_0)[int(16)]))) {
#line 527
							die_0(int(1), kernelContext_33);

							return;
						}
						*(&(kernelContext_33->globalParams_0->S_0)[sp_24]) = *(&(kernelContext_33->globalParams_0->H_0)[_S237 + int(3)]);
						*(&(kernelContext_33->globalParams_0->S_0)[sp_24 + int(1)]) = *(&(kernelContext_33->globalParams_0->H_0)[_S237 + int(2)]);

#line 532
						sp_25 = _S241;

#line 526
					} else {
#line 526
						sp_25 = sp_24;

#line 526
					}

#line 523
				}

#line 519
			}

#line 506
		}

#line 506
		sp_23 = sp_25;

#line 501
	}

#line 539
	return;
}

#line 541
static void key_args_0(int32_t args_0, int32_t n_3, int32_t s_7, KernelContext_0 *kernelContext_34) {
#line 542
	*(&(kernelContext_34->globalParams_0->R_0)[int(4)]) = int(0);
	*(&(kernelContext_34->globalParams_0->R_0)[int(5)]) = int(0);

#line 543
	int32_t i_8 = int(0);

	for (;;) {
#line 545
		if (i_8 < n_3) {
		} else {
#line 545
			break;
		}

#line 545
		key_term_0(*(&(kernelContext_34->globalParams_0->H_0)[args_0 + i_8]), s_7, kernelContext_34);

#line 545
		i_8 = i_8 + int(1);

#line 545
	}

	if ((*(&(kernelContext_34->globalParams_0->R_0)[int(5)])) > int(1024)) {
#line 549
		die_0(int(5), kernelContext_34);

#line 549
	}

	return;
}

#line 713
static int32_t qword_0(int32_t rel_0, int32_t j_0, KernelContext_0 *kernelContext_35) {
#line 714
	if (j_0 == int(0)) {
#line 715
		return rel_0;
	}
	if (j_0 == int(1)) {
#line 718
		return *(&(kernelContext_35->globalParams_0->R_0)[int(4)]);
	}
	return *(&(kernelContext_35->globalParams_0->K_0)[j_0 - int(2)]);
}

#line 733
static int32_t trie_get_0(int32_t t_8, int32_t w_0, KernelContext_0 *kernelContext_36) {
#line 734
	int32_t *_S242 = (&(kernelContext_36->globalParams_0->H_0)[t_8 + int(1)]);

#line 734
	int32_t l_0 = int(0);

#line 734
	int32_t a_6 = *_S242;

	for (;;) {
#line 736
		bool _S243;

#line 736
		if (l_0 < int(7)) {
#line 736
			_S243 = a_6 != int(0);

#line 736
		} else {
#line 736
			_S243 = false;

#line 736
		}

#line 736
		if (_S243) {
		} else {
#line 736
			break;
		}

		uint32_t _S244 = uint32_t(*(&(kernelContext_36->globalParams_0->H_0)[a_6]));

#line 739
		uint32_t _S245 = uint32_t(int32_t((uint32_t(w_0) >> uint32_t(int(5) * l_0)) & 31U));

#line 739
		if (((_S244 >> _S245) & 1U) == 0U) {
#line 740
			return int(0);
		}
		int32_t *_S246 = (&(kernelContext_36->globalParams_0->H_0)[a_6 + int(1) + int32_t((U32_countbits((_S244 & ((1U << _S245) - 1U)))))]);

#line 742
		l_0 = l_0 + int(1);

#line 742
		a_6 = *_S246;

#line 736
	}

#line 745
	return a_6;
}

#line 554
static int32_t key_eq_0(int32_t k_5, int32_t len_0, KernelContext_0 *kernelContext_37) {
#line 555
	if (len_0 != (*(&(kernelContext_37->globalParams_0->R_0)[int(4)]))) {
#line 556
		return int(0);
	}

#line 556
	int32_t i_9 = int(0);

	for (;;) {
#line 559
		if (i_9 < len_0) {
		} else {
#line 559
			break;
		}

#line 560
		if ((*(&(kernelContext_37->globalParams_0->H_0)[k_5 + i_9])) != (*(&(kernelContext_37->globalParams_0->K_0)[i_9]))) {
#line 561
			return int(0);
		}

#line 561
		i_9 = i_9 + int(1);

#line 559
	}

#line 565
	return int(1);
}

#line 787
static int32_t key_node_0(int32_t rel_1, KernelContext_0 *kernelContext_38) {
#line 787
	bool _S247;

#line 787
	bool _S248;
	if ((*(&(kernelContext_38->globalParams_0->R_0)[int(35)])) == int(0)) {
#line 789
		return int(0);
	}

#line 789
	int32_t t_9 = *(&(kernelContext_38->globalParams_0->R_0)[int(35)]);

#line 789
	int32_t j_1 = int(0);

	for (;;) {
#line 793
		bool _S249 = t_9 > int(0);

#line 793
		_S247 = _S249;

#line 793
		if (_S249) {
#line 793
			_S248 = j_1 < (*(&(kernelContext_38->globalParams_0->R_0)[int(4)]) + int(2));

#line 793
		} else {
#line 793
			_S248 = false;

#line 793
		}

#line 793
		if (_S248) {
		} else {
#line 793
			break;
		}

#line 793
		int32_t _S250 = qword_0(rel_1, j_1, kernelContext_38);

#line 793
		int32_t _S251 = trie_get_0(t_9, _S250, kernelContext_38);

		int32_t _S252 = j_1 + int(1);

#line 795
		t_9 = _S251;

#line 795
		j_1 = _S252;

#line 793
	}

	if (_S247) {
#line 797
		_S248 = true;

#line 797
	} else {
#line 797
		_S248 = t_9 == int(0);

#line 797
	}

#line 797
	if (_S248) {
#line 798
		return int(0);
	}
	int32_t e_1 = int(0) - t_9;
	if ((*(&(kernelContext_38->globalParams_0->H_0)[e_1])) == rel_1) {
#line 801
		int32_t _S253 = key_eq_0(*(&(kernelContext_38->globalParams_0->H_0)[e_1 + int(2)]), *(&(kernelContext_38->globalParams_0->H_0)[e_1 + int(3)]), kernelContext_38);

#line 801
		_S248 = _S253 == int(1);

#line 801
	} else {
#line 801
		_S248 = false;

#line 801
	}

#line 801
	if (_S248) {
#line 802
		return e_1;
	} else {
#line 804
		return int(0);
	}

#line 804
}

#line 854
static int32_t table_find_0(int32_t rel_2, int32_t args_1, int32_t n_4, int32_t s_8, KernelContext_0 *kernelContext_39) {
#line 854
	key_args_0(args_1, n_4, s_8, kernelContext_39);

	if ((*(&(kernelContext_39->globalParams_0->R_0)[int(3)])) == int(0)) {
#line 857
		*(&(kernelContext_39->globalParams_0->R_0)[int(35)]) = int(0);

#line 856
	}

#line 856
	int32_t _S254 = key_node_0(rel_2, kernelContext_39);

	return _S254;
}

#line 568
static int32_t key_copy_0(KernelContext_0 *kernelContext_40) {
#line 568
	int32_t _S255 = alloc_0(*(&(kernelContext_40->globalParams_0->R_0)[int(4)]) + int(1), kernelContext_40);

#line 568
	int32_t i_10 = int(0);

	for (;;) {
#line 571
		bool _S256;

#line 571
		if (i_10 < (*(&(kernelContext_40->globalParams_0->R_0)[int(4)]))) {
#line 571
			_S256 = (*(&(kernelContext_40->globalParams_0->R_0)[int(1)])) == int(0);

#line 571
		} else {
#line 571
			_S256 = false;

#line 571
		}

#line 571
		if (_S256) {
		} else {
#line 571
			break;
		}

#line 572
		*(&(kernelContext_40->globalParams_0->H_0)[_S255 + i_10]) = *(&(kernelContext_40->globalParams_0->K_0)[i_10]);

#line 572
		i_10 = i_10 + int(1);

#line 571
	}

	return _S255;
}

#line 780
static int32_t trie_node_0(KernelContext_0 *kernelContext_41) {
#line 780
	int32_t _S257 = alloc_0(int(2), kernelContext_41);

	*(&(kernelContext_41->globalParams_0->H_0)[_S257]) = int(0);
	*(&(kernelContext_41->globalParams_0->H_0)[_S257 + int(1)]) = int(0);
	return _S257;
}

#line 748
static int32_t trie_slot_0(int32_t t_10, int32_t w_1, KernelContext_0 *kernelContext_42) {
#line 749
	int32_t _S258 = t_10 + int(1);

#line 749
	int32_t l_1 = int(0);

#line 749
	int32_t slot_0 = _S258;

	for (;;) {
#line 751
		bool _S259;

#line 751
		if (l_1 < int(7)) {
#line 751
			_S259 = (*(&(kernelContext_42->globalParams_0->R_0)[int(1)])) == int(0);

#line 751
		} else {
#line 751
			_S259 = false;

#line 751
		}

#line 751
		if (_S259) {
		} else {
#line 751
			break;
		}

#line 752
		int32_t *_S260 = (&(kernelContext_42->globalParams_0->H_0)[slot_0]);

#line 752
		int32_t a_7 = *_S260;
		int32_t ix_0 = int32_t((uint32_t(w_1) >> uint32_t(int(5) * l_1)) & 31U);

#line 753
		int32_t bm_0;
		if ((*_S260) == int(0)) {
#line 754
			bm_0 = int(0);

#line 754
		} else {
#line 754
			bm_0 = *(&(kernelContext_42->globalParams_0->H_0)[a_7]);

#line 754
		}
		uint32_t _S261 = uint32_t(bm_0);

#line 755
		uint32_t _S262 = uint32_t(ix_0);

#line 755
		uint32_t _S263 = 1U << _S262;

#line 755
		int32_t pos_0 = int32_t((U32_countbits((_S261 & (_S263 - 1U)))));

#line 755
		bool _S264;
		if (a_7 != int(0)) {
#line 756
			_S264 = ((_S261 >> _S262) & 1U) != 0U;

#line 756
		} else {
#line 756
			_S264 = false;

#line 756
		}

#line 756
		if (_S264) {
#line 756
			slot_0 = a_7 + int(1) + pos_0;

#line 756
		} else {
			int32_t n_5 = int32_t((U32_countbits((_S261))));

#line 759
			int32_t _S265 = alloc_0(n_5 + int(2), kernelContext_42);

			*(&(kernelContext_42->globalParams_0->H_0)[_S265]) = int32_t(_S261 | _S263);

#line 761
			int32_t i_11 = int(0);

			for (;;) {
#line 763
				bool _S266;

#line 763
				if (i_11 < pos_0) {
#line 763
					_S266 = (*(&(kernelContext_42->globalParams_0->R_0)[int(1)])) == int(0);

#line 763
				} else {
#line 763
					_S266 = false;

#line 763
				}

#line 763
				if (_S266) {
				} else {
#line 763
					break;
				}

#line 764
				*(&(kernelContext_42->globalParams_0->H_0)[_S265 + int(1) + i_11]) = *(&(kernelContext_42->globalParams_0->H_0)[a_7 + int(1) + i_11]);

#line 764
				i_11 = i_11 + int(1);

#line 763
			}

			int32_t _S267 = _S265 + int(1) + pos_0;

#line 767
			*(&(kernelContext_42->globalParams_0->H_0)[_S267]) = int(0);

#line 767
			int32_t i_12 = i_11;
			for (;;) {
#line 768
				bool _S268;

#line 768
				if (i_12 < n_5) {
#line 768
					_S268 = (*(&(kernelContext_42->globalParams_0->R_0)[int(1)])) == int(0);

#line 768
				} else {
#line 768
					_S268 = false;

#line 768
				}

#line 768
				if (_S268) {
				} else {
#line 768
					break;
				}

#line 769
				*(&(kernelContext_42->globalParams_0->H_0)[_S265 + int(2) + i_12]) = *(&(kernelContext_42->globalParams_0->H_0)[a_7 + int(1) + i_12]);

#line 769
				i_12 = i_12 + int(1);

#line 768
			}

			*(&(kernelContext_42->globalParams_0->H_0)[slot_0]) = _S265;

#line 772
			slot_0 = _S267;

#line 756
		}

#line 756
		l_1 = l_1 + int(1);

#line 751
	}

#line 777
	return slot_0;
}

#line 723
static int32_t eword_0(int32_t e_2, int32_t j_2, KernelContext_0 *kernelContext_43) {
#line 724
	if (j_2 == int(0)) {
#line 725
		return *(&(kernelContext_43->globalParams_0->H_0)[e_2]);
	}
	if (j_2 == int(1)) {
#line 728
		return *(&(kernelContext_43->globalParams_0->H_0)[e_2 + int(3)]);
	}
	return *(&(kernelContext_43->globalParams_0->H_0)[*(&(kernelContext_43->globalParams_0->H_0)[e_2 + int(2)]) + j_2 - int(2)]);
}

#line 808
static void key_put_0(int32_t rel_3, int32_t e_3, KernelContext_0 *kernelContext_44) {
#line 809
	if ((*(&(kernelContext_44->globalParams_0->R_0)[int(35)])) == int(0)) {
#line 810
		int32_t *_S269 = (&(kernelContext_44->globalParams_0->R_0)[int(35)]);

#line 810
		int32_t _S270 = trie_node_0(kernelContext_44);

#line 810
		*_S269 = _S270;

#line 809
	}

	int32_t *_S271 = (&(kernelContext_44->globalParams_0->R_0)[int(35)]);

#line 812
	int32_t go_6 = int(1);

#line 812
	int32_t t_11 = *_S271;

#line 812
	int32_t j_3 = int(0);

	for (;;) {
#line 815
		bool _S272;

#line 815
		if (go_6 == int(1)) {
#line 815
			_S272 = (*(&(kernelContext_44->globalParams_0->R_0)[int(1)])) == int(0);

#line 815
		} else {
#line 815
			_S272 = false;

#line 815
		}

#line 815
		if (_S272) {
		} else {
#line 815
			break;
		}

#line 815
		int32_t _S273 = qword_0(rel_3, j_3, kernelContext_44);

#line 815
		int32_t _S274 = trie_slot_0(t_11, _S273, kernelContext_44);

		int32_t *_S275 = (&(kernelContext_44->globalParams_0->H_0)[_S274]);

#line 817
		int32_t ch_0 = *_S275;

#line 817
		int32_t go_7;

#line 817
		int32_t j_4;

#line 817
		int32_t t_12;
		if ((*_S275) == int(0)) {
#line 819
			*(&(kernelContext_44->globalParams_0->H_0)[_S274]) = int(0) - e_3;

#line 819
			go_7 = int(0);

#line 819
			t_12 = t_11;

#line 819
			j_4 = j_3;

#line 818
		} else {
			if (ch_0 > int(0)) {
				int32_t _S276 = j_3 + int(1);

#line 824
				go_7 = go_6;

#line 824
				t_12 = ch_0;

#line 824
				j_4 = _S276;

#line 822
			} else {
				int32_t _S277 = int(0) - ch_0;
				int32_t _S278 = j_3 + int(1);

#line 827
				int32_t _S279 = trie_node_0(kernelContext_44);

				*(&(kernelContext_44->globalParams_0->H_0)[_S274]) = _S279;

#line 829
				go_7 = go_6;

#line 829
				j_4 = _S278;

#line 829
				t_12 = _S279;

				for (;;) {
#line 831
					bool _S280;

#line 831
					if (go_7 == int(1)) {
#line 831
						_S280 = (*(&(kernelContext_44->globalParams_0->R_0)[int(1)])) == int(0);

#line 831
					} else {
#line 831
						_S280 = false;

#line 831
					}

#line 831
					if (_S280) {
					} else {
#line 831
						break;
					}

#line 831
					int32_t _S281 = qword_0(rel_3, j_4, kernelContext_44);

#line 831
					int32_t _S282 = eword_0(_S277, j_4, kernelContext_44);

					if (_S281 == _S282) {
#line 834
						int32_t _S283 = trie_slot_0(t_12, _S281, kernelContext_44);

#line 834
						int32_t _S284 = trie_node_0(kernelContext_44);

						*(&(kernelContext_44->globalParams_0->H_0)[_S283]) = _S284;

#line 837
						j_4 = j_4 + int(1);

#line 837
						t_12 = _S284;

#line 834
					} else {
#line 834
						int32_t _S285 = trie_slot_0(t_12, _S282, kernelContext_44);

#line 842
						*(&(kernelContext_44->globalParams_0->H_0)[_S285]) = int(0) - _S277;

#line 842
						int32_t _S286 = trie_slot_0(t_12, _S281, kernelContext_44);

						*(&(kernelContext_44->globalParams_0->H_0)[_S286]) = int(0) - e_3;

#line 844
						go_7 = int(0);

#line 834
					}

#line 831
				}

#line 822
			}

#line 818
		}

#line 818
		go_6 = go_7;

#line 818
		t_11 = t_12;

#line 818
		j_3 = j_4;

#line 815
	}

#line 851
	return;
}

#line 449
static int32_t unit_0(int32_t st_2, KernelContext_0 *kernelContext_45) {
#line 449
	int32_t _S287 = sn_0(int(2), kernelContext_45);

	*(&(kernelContext_45->globalParams_0->H_0)[_S287 + int(1)]) = st_2;
	*(&(kernelContext_45->globalParams_0->H_0)[_S287 + int(2)]) = int(24);
	return _S287;
}

#line 483
static int32_t with_sub_0(int32_t st_3, int32_t sub_0, KernelContext_0 *kernelContext_46) {
#line 483
	int32_t _S288 = dup_state_0(st_3, kernelContext_46);

	*(&(kernelContext_46->globalParams_0->H_0)[_S288]) = sub_0;
	return _S288;
}

#line 463
static int32_t bind_0(int32_t a_8, int32_t g_3, int32_t f_3, KernelContext_0 *kernelContext_47) {
#line 463
	int32_t _S289 = sn_0(int(5), kernelContext_47);

	*(&(kernelContext_47->globalParams_0->H_0)[_S289 + int(2)]) = a_8;
	*(&(kernelContext_47->globalParams_0->H_0)[_S289 + int(1)]) = g_3;
	*(&(kernelContext_47->globalParams_0->H_0)[_S289 + int(3)]) = f_3;
	return _S289;
}

#line 456
static int32_t mplus_0(int32_t a_9, int32_t b_4, KernelContext_0 *kernelContext_48) {
#line 456
	int32_t _S290 = sn_0(int(4), kernelContext_48);

	*(&(kernelContext_48->globalParams_0->H_0)[_S290 + int(2)]) = a_9;
	*(&(kernelContext_48->globalParams_0->H_0)[_S290 + int(3)]) = b_4;
	return _S290;
}

#line 1062
static int32_t eval_0(int32_t pc0_1, int32_t frame_2, int32_t st_4, KernelContext_0 *kernelContext_49) {
#line 1062
	bool _S291;

	int32_t pc_5 = pc0_1;

#line 1064
	int32_t mode_0 = int(0);

#line 1064
	int32_t sp_26 = int(0);

#line 1064
	int32_t res_0 = int(24);

	for (;;) {
#line 1067
		if ((*(&(kernelContext_49->globalParams_0->R_0)[int(1)])) == int(0)) {
		} else {
#line 1067
			break;
		}

#line 1067
		int32_t mode_1;

#line 1067
		int32_t sp_27;

#line 1067
		int32_t res_1;
		if (mode_0 == int(0)) {
#line 1069
			if ((*(&(kernelContext_49->globalParams_0->R_0)[int(2)])) == int(0)) {
#line 1069
				die_0(int(2), kernelContext_49);

				return int(24);
			}
			*(&(kernelContext_49->globalParams_0->R_0)[int(2)]) = *(&(kernelContext_49->globalParams_0->R_0)[int(2)]) - int(1);
			int32_t *_S292 = (&(kernelContext_49->globalParams_0->W_0)[pc_5]);

#line 1074
			int32_t op_2 = *_S292;
			pc_5 = pc_5 + int(1);

			if ((*_S292) == int(1)) {
#line 1078
				int32_t _S293 = unit_0(st_4, kernelContext_49);

#line 1078
				mode_1 = int(1);

#line 1078
				sp_27 = sp_26;

#line 1078
				res_1 = _S293;

#line 1078
			} else {
				if (op_2 == int(2)) {
#line 1081
					mode_1 = int(1);

#line 1081
					sp_27 = sp_26;

#line 1081
					res_1 = int(24);

#line 1081
				} else {
					bool _S294 = op_2 == int(3);

#line 1084
					bool _S295;

#line 1084
					if (_S294) {
#line 1084
						_S295 = true;

#line 1084
					} else {
#line 1084
						_S295 = op_2 == int(4);

#line 1084
					}

#line 1084
					if (_S295) {
#line 1084
						int32_t _S296 = inst_0(&pc_5, frame_2, kernelContext_49);

#line 1084
						int32_t _S297 = inst_0(&pc_5, frame_2, kernelContext_49);

						int32_t sub_1 = *(&(kernelContext_49->globalParams_0->H_0)[st_4]);

#line 1087
						int32_t _S298 = unify_0(_S296, _S297, &sub_1, kernelContext_49);

						if (_S294) {
#line 1090
							if (_S298 == int(1)) {
#line 1090
								int32_t _S299 = with_sub_0(st_4, sub_1, kernelContext_49);

#line 1090
								int32_t _S300 = unit_0(_S299, kernelContext_49);

#line 1090
								res_1 = _S300;

#line 1090
							} else {
#line 1090
								res_1 = int(24);

#line 1090
							}

#line 1089
						} else {
#line 1096
							if (_S298 == int(1)) {
#line 1096
								res_1 = int(24);

#line 1096
							} else {
#line 1096
								int32_t _S301 = unit_0(st_4, kernelContext_49);

#line 1096
								res_1 = _S301;

#line 1096
							}

#line 1089
						}

#line 1089
						mode_1 = int(1);

#line 1089
						sp_27 = sp_26;

#line 1084
					} else {
#line 1084
						bool _S302;

#line 1103
						if (op_2 == int(5)) {
#line 1103
							_S302 = true;

#line 1103
						} else {
#line 1103
							_S302 = op_2 == int(6);

#line 1103
						}

#line 1103
						if (_S302) {
#line 1104
							int32_t _S303 = sp_26 + int(2);

#line 1104
							if (_S303 > (*(&(kernelContext_49->globalParams_0->R_0)[int(18)]))) {
#line 1104
								die_0(int(1), kernelContext_49);

								return int(24);
							}
							*(&(kernelContext_49->globalParams_0->EV_0)[sp_26]) = op_2;
							*(&(kernelContext_49->globalParams_0->EV_0)[sp_26 + int(1)]) = pc_5 + int(1) + *(&(kernelContext_49->globalParams_0->W_0)[pc_5]);

							pc_5 = pc_5 + int(1);

#line 1111
							mode_1 = int(0);

#line 1111
							sp_27 = _S303;

#line 1111
							res_1 = int(24);

#line 1103
						} else {
#line 1103
							bool _S304;

#line 1114
							if (op_2 == int(7)) {
#line 1115
								int32_t r_8 = *(&(kernelContext_49->globalParams_0->W_0)[pc_5]);
								int32_t *_S305 = (&(kernelContext_49->globalParams_0->W_0)[pc_5 + int(1)]);

#line 1116
								int32_t n_6 = *_S305;
								pc_5 = pc_5 + int(2);

#line 1117
								int32_t _S306 = alloc_0(*_S305 + int(1), kernelContext_49);

#line 1117
								mode_1 = int(0);

								for (;;) {
#line 1120
									if (mode_1 < n_6) {
#line 1120
										_S304 = (*(&(kernelContext_49->globalParams_0->R_0)[int(1)])) == int(0);

#line 1120
									} else {
#line 1120
										_S304 = false;

#line 1120
									}

#line 1120
									if (_S304) {
									} else {
#line 1120
										break;
									}

#line 1120
									int32_t _S307 = inst_0(&pc_5, frame_2, kernelContext_49);

									*(&(kernelContext_49->globalParams_0->H_0)[_S306 + mode_1]) = _S307;

#line 1122
									mode_1 = mode_1 + int(1);

#line 1120
								}

#line 1120
								int32_t _S308 = sn_0(int(6), kernelContext_49);

#line 1126
								*(&(kernelContext_49->globalParams_0->H_0)[_S308 + int(4)]) = r_8;
								*(&(kernelContext_49->globalParams_0->H_0)[_S308 + int(5)]) = _S306;
								*(&(kernelContext_49->globalParams_0->H_0)[_S308 + int(1)]) = st_4;

#line 1128
								int32_t _S309 = imm_0(_S308, kernelContext_49);

#line 1128
								res_1 = _S309;

#line 1114
							} else {
#line 1131
								if (op_2 == int(8)) {
#line 1132
									int32_t aop_2 = *(&(kernelContext_49->globalParams_0->W_0)[pc_5]);
									pc_5 = pc_5 + int(1);

#line 1133
									int32_t _S310 = inst_0(&pc_5, frame_2, kernelContext_49);

#line 1133
									int32_t _S311 = walk_0(_S310, *(&(kernelContext_49->globalParams_0->H_0)[st_4]), kernelContext_49);

#line 1133
									int32_t _S312 = inst_0(&pc_5, frame_2, kernelContext_49);

#line 1133
									int32_t _S313 = walk_0(_S312, *(&(kernelContext_49->globalParams_0->H_0)[st_4]), kernelContext_49);

#line 1133
									int32_t _S314 = inst_0(&pc_5, frame_2, kernelContext_49);

#line 1133
									int32_t _S315 = arith_0(aop_2, _S311, _S313, kernelContext_49);

#line 1138
									if (_S315 != int(0)) {
#line 1139
										int32_t sub_2 = *(&(kernelContext_49->globalParams_0->H_0)[st_4]);

#line 1139
										int32_t _S316 = unify_0(_S314, _S315, &sub_2, kernelContext_49);

										if (_S316 == int(1)) {
#line 1141
											int32_t _S317 = with_sub_0(st_4, sub_2, kernelContext_49);

#line 1141
											int32_t _S318 = unit_0(_S317, kernelContext_49);

#line 1141
											res_1 = _S318;

#line 1141
										} else {
#line 1141
											res_1 = int(24);

#line 1141
										}

#line 1138
									} else {
#line 1138
										res_1 = int(24);

#line 1138
									}

#line 1131
								} else {
#line 1148
									if (op_2 == int(9)) {
#line 1148
										int32_t _S319 = alloc_0(int(4), kernelContext_49);

										*(&(kernelContext_49->globalParams_0->H_0)[_S319]) = *(&(kernelContext_49->globalParams_0->W_0)[pc_5]);
										int32_t _S320 = _S319 + int(1);

#line 1151
										*(&(kernelContext_49->globalParams_0->H_0)[_S320]) = *(&(kernelContext_49->globalParams_0->W_0)[pc_5 + int(1)]);
										pc_5 = pc_5 + int(2);
										int32_t *_S321 = (&(kernelContext_49->globalParams_0->H_0)[_S320]);

#line 1153
										int32_t n_7 = *_S321;

#line 1153
										int32_t _S322 = alloc_0(*_S321 + int(1), kernelContext_49);

										*(&(kernelContext_49->globalParams_0->H_0)[_S319 + int(2)]) = _S322;

#line 1155
										mode_1 = int(0);

										for (;;) {
#line 1157
											if (mode_1 < n_7) {
#line 1157
												_S304 = (*(&(kernelContext_49->globalParams_0->R_0)[int(1)])) == int(0);

#line 1157
											} else {
#line 1157
												_S304 = false;

#line 1157
											}

#line 1157
											if (_S304) {
											} else {
#line 1157
												break;
											}

#line 1157
											int32_t _S323 = inst_0(&pc_5, frame_2, kernelContext_49);

											*(&(kernelContext_49->globalParams_0->H_0)[_S322 + mode_1]) = _S323;

#line 1159
											mode_1 = mode_1 + int(1);

#line 1157
										}

#line 1162
										*(&(kernelContext_49->globalParams_0->H_0)[_S319 + int(3)]) = *(&(kernelContext_49->globalParams_0->H_0)[st_4 + int(3)]);

#line 1162
										int32_t _S324 = dup_state_0(st_4, kernelContext_49);

										*(&(kernelContext_49->globalParams_0->H_0)[_S324 + int(3)]) = _S319;

#line 1164
										int32_t _S325 = unit_0(_S324, kernelContext_49);

#line 1164
										res_1 = _S325;

#line 1148
									} else {
#line 1167
										if (op_2 == int(10)) {
#line 1167
											int32_t _S326 = alloc_0(int(3), kernelContext_49);

											*(&(kernelContext_49->globalParams_0->H_0)[_S326]) = *(&(kernelContext_49->globalParams_0->W_0)[pc_5]);
											pc_5 = pc_5 + int(1);

#line 1170
											int32_t _S327 = inst_0(&pc_5, frame_2, kernelContext_49);

											int32_t *_S328 = (&(kernelContext_49->globalParams_0->H_0)[_S326 + int(1)]);

#line 1172
											int32_t _S329 = walk_0(_S327, *(&(kernelContext_49->globalParams_0->H_0)[st_4]), kernelContext_49);

#line 1172
											*_S328 = _S329;
											*(&(kernelContext_49->globalParams_0->H_0)[_S326 + int(2)]) = *(&(kernelContext_49->globalParams_0->H_0)[st_4 + int(2)]);

#line 1173
											int32_t _S330 = dup_state_0(st_4, kernelContext_49);

											*(&(kernelContext_49->globalParams_0->H_0)[_S330 + int(2)]) = _S326;

#line 1175
											int32_t _S331 = unit_0(_S330, kernelContext_49);

#line 1175
											res_1 = _S331;

#line 1167
										} else {
#line 1178
											if (op_2 == int(11)) {
#line 1179
												int32_t _S332 = *(&(kernelContext_49->globalParams_0->W_0)[pc_5]);
												pc_5 = pc_5 + int(1);

#line 1180
												int32_t _S333 = inst_0(&pc_5, frame_2, kernelContext_49);

#line 1180
												mode_1 = *(&(kernelContext_49->globalParams_0->H_0)[st_4 + int(2)]);

												for (;;) {
#line 1183
													bool _S334 = mode_1 != int(0);

#line 1183
													_S291 = _S334;

#line 1183
													if (_S334) {
#line 1183
														_S304 = (*(&(kernelContext_49->globalParams_0->H_0)[mode_1])) != _S332;

#line 1183
													} else {
#line 1183
														_S304 = false;

#line 1183
													}

#line 1183
													if (_S304) {
													} else {
#line 1183
														break;
													}

#line 1183
													mode_1 = *(&(kernelContext_49->globalParams_0->H_0)[mode_1 + int(2)]);

#line 1183
												}

												if (_S291) {
#line 1187
													sp_27 = *(&(kernelContext_49->globalParams_0->H_0)[mode_1 + int(1)]);

#line 1187
												} else {
#line 1187
													sp_27 = int(16);

#line 1187
												}

												int32_t sub_3 = *(&(kernelContext_49->globalParams_0->H_0)[st_4]);

#line 1190
												int32_t _S335 = unify_0(_S333, sp_27, &sub_3, kernelContext_49);

												if (_S335 == int(1)) {
#line 1192
													int32_t _S336 = with_sub_0(st_4, sub_3, kernelContext_49);

#line 1192
													int32_t _S337 = unit_0(_S336, kernelContext_49);

#line 1192
													res_1 = _S337;

#line 1192
												} else {
#line 1192
													res_1 = int(24);

#line 1192
												}

#line 1178
											} else {
#line 1178
												die_0(int(3), kernelContext_49);

#line 1199
												return int(24);
											}

#line 1167
										}

#line 1148
									}

#line 1131
								}

#line 1114
							}

#line 1114
							mode_1 = int(1);

#line 1114
							sp_27 = sp_26;

#line 1103
						}

#line 1084
					}

#line 1081
				}

#line 1078
			}

#line 1068
		} else {
#line 1210
			if (sp_26 == int(0)) {
#line 1211
				return res_0;
			}
			int32_t sp_28 = sp_26 - int(2);
			int32_t *_S338 = (&(kernelContext_49->globalParams_0->EV_0)[sp_28]);

#line 1214
			int32_t fk_0 = *_S338;
			int32_t _S339 = sp_28 + int(1);

#line 1215
			int32_t fv_0 = *(&(kernelContext_49->globalParams_0->EV_0)[_S339]);
			if ((*_S338) == int(5)) {
#line 1216
				int32_t _S340 = bind_0(res_0, fv_0, frame_2, kernelContext_49);

#line 1216
				mode_1 = mode_0;

#line 1216
				sp_27 = sp_28;

#line 1216
				res_1 = _S340;

#line 1216
			} else {
				if (fk_0 == int(6)) {
#line 1220
					*(&(kernelContext_49->globalParams_0->EV_0)[sp_28]) = int(7);
					*(&(kernelContext_49->globalParams_0->EV_0)[_S339]) = res_0;
					int32_t _S341 = sp_28 + int(2);
					pc_5 = fv_0;

#line 1223
					mode_1 = int(0);

#line 1223
					sp_27 = _S341;

#line 1223
					res_1 = res_0;

#line 1219
				} else {
#line 1219
					int32_t _S342 = mplus_0(fv_0, res_0, kernelContext_49);

#line 1219
					mode_1 = mode_0;

#line 1219
					sp_27 = sp_28;

#line 1219
					res_1 = _S342;

#line 1219
				}

#line 1216
			}

#line 1068
		}

#line 1068
		mode_0 = mode_1;

#line 1068
		sp_26 = sp_27;

#line 1068
		res_0 = res_1;

#line 1067
	}

#line 1231
	return int(24);
}

#line 875
static int32_t wait_resume_0(int32_t w_2, KernelContext_0 *kernelContext_50) {
#line 876
	int32_t _S343 = *(&(kernelContext_50->globalParams_0->H_0)[w_2 + int(9)]);
	int32_t _S344 = *(&(kernelContext_50->globalParams_0->H_0)[w_2 + int(8)]);

#line 877
	int32_t i_13 = int(0);

	for (;;) {
#line 879
		if (i_13 < _S343) {
		} else {
#line 879
			break;
		}

#line 880
		int32_t *_S345 = (&(kernelContext_50->globalParams_0->H_0)[_S344 + i_13]);

#line 880
		int32_t x_5 = *_S345;
		if ((*(&(kernelContext_50->globalParams_0->H_0)[*(&(kernelContext_50->globalParams_0->H_0)[*_S345]) + int(7)])) != (*(&(kernelContext_50->globalParams_0->H_0)[*_S345 + int(1)]))) {
#line 882
			if (_S343 == int(1)) {
#line 883
				return *(&(kernelContext_50->globalParams_0->H_0)[x_5 + int(2)]);
			}

#line 883
			int32_t _S346 = sn_0(int(7), kernelContext_50);

#line 883
			int32_t _S347 = alloc_0(_S343, kernelContext_50);

			*(&(kernelContext_50->globalParams_0->H_0)[_S346 + int(8)]) = _S347;

#line 887
			int32_t j_5 = int(0);

#line 887
			int32_t cnt_0 = int(0);

			for (;;) {
#line 890
				bool _S348;

#line 890
				if (j_5 < _S343) {
#line 890
					_S348 = (*(&(kernelContext_50->globalParams_0->R_0)[int(1)])) == int(0);

#line 890
				} else {
#line 890
					_S348 = false;

#line 890
				}

#line 890
				if (_S348) {
				} else {
#line 890
					break;
				}

#line 891
				if (j_5 != i_13) {
#line 892
					*(&(kernelContext_50->globalParams_0->H_0)[_S347 + cnt_0]) = *(&(kernelContext_50->globalParams_0->H_0)[_S344 + j_5]);

#line 892
					cnt_0 = cnt_0 + int(1);

#line 891
				}

#line 891
				j_5 = j_5 + int(1);

#line 890
			}

#line 897
			*(&(kernelContext_50->globalParams_0->H_0)[_S346 + int(9)]) = cnt_0;

#line 897
			int32_t _S349 = mplus_0(*(&(kernelContext_50->globalParams_0->H_0)[x_5 + int(2)]), _S346, kernelContext_50);
			return _S349;
		}

#line 898
		i_13 = i_13 + int(1);

#line 879
	}

#line 902
	return int(0);
}

static int32_t wait_merge_0(int32_t a_10, int32_t b_5, KernelContext_0 *kernelContext_51) {
#line 905
	bool _S350;

#line 905
	int32_t _S351 = sn_0(int(7), kernelContext_51);

	int32_t *_S352 = (&(kernelContext_51->globalParams_0->H_0)[a_10 + int(9)]);

#line 907
	int32_t na_0 = *_S352;
	int32_t *_S353 = (&(kernelContext_51->globalParams_0->H_0)[b_5 + int(9)]);

#line 908
	int32_t nb_0 = *_S353;
	int32_t _S354 = *_S352 + *_S353;

#line 909
	int32_t _S355 = alloc_0(_S354, kernelContext_51);
	*(&(kernelContext_51->globalParams_0->H_0)[_S351 + int(8)]) = _S355;
	*(&(kernelContext_51->globalParams_0->H_0)[_S351 + int(9)]) = _S354;

#line 911
	int32_t i_14 = int(0);

	for (;;) {
#line 913
		if (i_14 < na_0) {
#line 913
			_S350 = (*(&(kernelContext_51->globalParams_0->R_0)[int(1)])) == int(0);

#line 913
		} else {
#line 913
			_S350 = false;

#line 913
		}

#line 913
		if (_S350) {
		} else {
#line 913
			break;
		}

#line 914
		*(&(kernelContext_51->globalParams_0->H_0)[_S355 + i_14]) = *(&(kernelContext_51->globalParams_0->H_0)[*(&(kernelContext_51->globalParams_0->H_0)[a_10 + int(8)]) + i_14]);

#line 914
		i_14 = i_14 + int(1);

#line 913
	}

#line 913
	i_14 = int(0);

#line 918
	for (;;) {
#line 918
		if (i_14 < nb_0) {
#line 918
			_S350 = (*(&(kernelContext_51->globalParams_0->R_0)[int(1)])) == int(0);

#line 918
		} else {
#line 918
			_S350 = false;

#line 918
		}

#line 918
		if (_S350) {
		} else {
#line 918
			break;
		}

#line 919
		*(&(kernelContext_51->globalParams_0->H_0)[_S355 + na_0 + i_14]) = *(&(kernelContext_51->globalParams_0->H_0)[*(&(kernelContext_51->globalParams_0->H_0)[b_5 + int(8)]) + i_14]);

#line 919
		i_14 = i_14 + int(1);

#line 918
	}

	return _S351;
}

static int32_t wait_map_0(int32_t w_3, int32_t kind_2, int32_t goal_0, int32_t frame_3, int32_t entry_0, KernelContext_0 *kernelContext_52) {
#line 925
	int32_t _S356 = sn_0(int(7), kernelContext_52);

	int32_t *_S357 = (&(kernelContext_52->globalParams_0->H_0)[w_3 + int(9)]);

#line 927
	int32_t nw_0 = *_S357;

#line 927
	int32_t _S358 = alloc_0(*_S357, kernelContext_52);

	*(&(kernelContext_52->globalParams_0->H_0)[_S356 + int(8)]) = _S358;
	*(&(kernelContext_52->globalParams_0->H_0)[_S356 + int(9)]) = nw_0;

#line 930
	int32_t i_15 = int(0);

	for (;;) {
#line 932
		bool _S359;

#line 932
		if (i_15 < nw_0) {
#line 932
			_S359 = (*(&(kernelContext_52->globalParams_0->R_0)[int(1)])) == int(0);

#line 932
		} else {
#line 932
			_S359 = false;

#line 932
		}

#line 932
		if (_S359) {
		} else {
#line 932
			break;
		}

#line 932
		int32_t _S360 = alloc_0(int(3), kernelContext_52);

#line 932
		cp_0(_S360, *(&(kernelContext_52->globalParams_0->H_0)[*(&(kernelContext_52->globalParams_0->H_0)[w_3 + int(8)]) + i_15]), int(3), kernelContext_52);

#line 932
		int32_t _S361 = sn_0(kind_2, kernelContext_52);

		int32_t _S362 = _S360 + int(2);

#line 936
		*(&(kernelContext_52->globalParams_0->H_0)[_S361 + int(2)]) = *(&(kernelContext_52->globalParams_0->H_0)[_S362]);
		if (kind_2 == int(5)) {
#line 938
			*(&(kernelContext_52->globalParams_0->H_0)[_S361 + int(1)]) = goal_0;
			*(&(kernelContext_52->globalParams_0->H_0)[_S361 + int(3)]) = frame_3;

#line 937
		} else {
			*(&(kernelContext_52->globalParams_0->H_0)[_S361 + int(4)]) = goal_0;
			*(&(kernelContext_52->globalParams_0->H_0)[_S361 + int(5)]) = frame_3;
			*(&(kernelContext_52->globalParams_0->H_0)[_S361 + int(6)]) = entry_0;

#line 937
		}

#line 945
		*(&(kernelContext_52->globalParams_0->H_0)[_S362]) = _S361;
		*(&(kernelContext_52->globalParams_0->H_0)[_S358 + i_15]) = _S360;

#line 946
		i_15 = i_15 + int(1);

#line 932
	}

#line 949
	return _S356;
}

#line 578
static int32_t answer_eq_0(int32_t e_4, int32_t i_16, KernelContext_0 *kernelContext_53) {
#line 579
	int32_t *_S363 = (&(kernelContext_53->globalParams_0->H_0)[e_4 + int(1)]);

#line 579
	int32_t n_8 = *_S363;

#line 579
	int32_t kk_0 = *_S363 - int(1);

#line 579
	int32_t sp_29 = int(0);

	for (;;) {
#line 583
		if (kk_0 >= int(0)) {
		} else {
#line 583
			break;
		}

#line 584
		int32_t _S364 = sp_29 + int(1);

#line 584
		if (_S364 > (*(&(kernelContext_53->globalParams_0->R_0)[int(16)]))) {
#line 584
			die_0(int(1), kernelContext_53);

			return int(0);
		}
		*(&(kernelContext_53->globalParams_0->S_0)[sp_29]) = *(&(kernelContext_53->globalParams_0->H_0)[*(&(kernelContext_53->globalParams_0->H_0)[e_4 + int(4)]) + i_16 * n_8 + kk_0]);

#line 588
		kk_0 = kk_0 - int(1);

#line 588
		sp_29 = _S364;

#line 583
	}

#line 583
	int32_t j_6 = int(0);

#line 592
	for (;;) {
#line 592
		bool _S365;

#line 592
		if (sp_29 > int(0)) {
#line 592
			_S365 = (*(&(kernelContext_53->globalParams_0->R_0)[int(1)])) == int(0);

#line 592
		} else {
#line 592
			_S365 = false;

#line 592
		}

#line 592
		if (_S365) {
		} else {
#line 592
			break;
		}

#line 593
		int32_t sp_30 = sp_29 - int(1);
		int32_t *_S366 = (&(kernelContext_53->globalParams_0->S_0)[sp_30]);

#line 594
		int32_t t_13 = *_S366;
		int32_t tag_2 = *(&(kernelContext_53->globalParams_0->H_0)[*_S366]);
		if (j_6 >= (*(&(kernelContext_53->globalParams_0->R_0)[int(4)]))) {
#line 597
			return int(0);
		}
		if ((*(&(kernelContext_53->globalParams_0->K_0)[j_6])) != tag_2) {
#line 600
			return int(0);
		}
		int32_t j_7 = j_6 + int(1);

#line 602
		int32_t sp_31;

#line 602
		int32_t j_8;
		if (tag_2 == int(1)) {
#line 604
			if (j_7 >= (*(&(kernelContext_53->globalParams_0->R_0)[int(4)]))) {
#line 605
				return int(0);
			}
			if ((*(&(kernelContext_53->globalParams_0->K_0)[j_7])) != ((*(&(kernelContext_53->globalParams_0->H_0)[t_13 + int(1)])) & int(2147483647))) {
#line 608
				return int(0);
			}
			int32_t _S367 = j_7 + int(1);

#line 610
			sp_31 = sp_30;

#line 610
			j_8 = _S367;

#line 603
		} else {
#line 603
			bool _S368;

#line 612
			if (tag_2 == int(2)) {
#line 612
				_S368 = true;

#line 612
			} else {
#line 612
				_S368 = tag_2 == int(3);

#line 612
			}

#line 612
			if (_S368) {
#line 613
				if (j_7 >= (*(&(kernelContext_53->globalParams_0->R_0)[int(4)]))) {
#line 614
					return int(0);
				}
				if ((*(&(kernelContext_53->globalParams_0->K_0)[j_7])) != (*(&(kernelContext_53->globalParams_0->H_0)[t_13 + int(2)]))) {
#line 617
					return int(0);
				}
				int32_t j_9 = j_7 + int(1);
				if (j_9 >= (*(&(kernelContext_53->globalParams_0->R_0)[int(4)]))) {
#line 621
					return int(0);
				}
				if ((*(&(kernelContext_53->globalParams_0->K_0)[j_9])) != (*(&(kernelContext_53->globalParams_0->H_0)[t_13 + int(3)]))) {
#line 624
					return int(0);
				}
				int32_t _S369 = j_9 + int(1);

#line 626
				sp_31 = sp_30;

#line 626
				j_8 = _S369;

#line 612
			} else {
#line 612
				bool _S370;

#line 628
				if (tag_2 == int(4)) {
#line 628
					_S370 = true;

#line 628
				} else {
#line 628
					_S370 = tag_2 == int(5);

#line 628
				}

#line 628
				if (_S370) {
#line 629
					if (j_7 >= (*(&(kernelContext_53->globalParams_0->R_0)[int(4)]))) {
#line 630
						return int(0);
					}
					if ((*(&(kernelContext_53->globalParams_0->K_0)[j_7])) != (*(&(kernelContext_53->globalParams_0->H_0)[t_13 + int(1)]))) {
#line 633
						return int(0);
					}
					int32_t _S371 = j_7 + int(1);

#line 635
					sp_31 = sp_30;

#line 635
					j_8 = _S371;

#line 628
				} else {
#line 637
					if (tag_2 == int(7)) {
#line 638
						int32_t _S372 = sp_30 + int(2);

#line 638
						if (_S372 > (*(&(kernelContext_53->globalParams_0->R_0)[int(16)]))) {
#line 638
							die_0(int(1), kernelContext_53);

							return int(0);
						}
						*(&(kernelContext_53->globalParams_0->S_0)[sp_30]) = *(&(kernelContext_53->globalParams_0->H_0)[t_13 + int(3)]);
						*(&(kernelContext_53->globalParams_0->S_0)[sp_30 + int(1)]) = *(&(kernelContext_53->globalParams_0->H_0)[t_13 + int(2)]);

#line 643
						sp_31 = _S372;

#line 637
					} else {
#line 637
						sp_31 = sp_30;

#line 637
					}

#line 637
					j_8 = j_7;

#line 628
				}

#line 612
			}

#line 603
		}

#line 603
		sp_29 = sp_31;

#line 603
		j_6 = j_8;

#line 592
	}

#line 650
	if (j_6 == (*(&(kernelContext_53->globalParams_0->R_0)[int(4)]))) {
#line 650
		kk_0 = int(1);

#line 650
	} else {
#line 650
		kk_0 = int(0);

#line 650
	}

#line 650
	return kk_0;
}

#line 1234
static int32_t whnf_0(int32_t s0_2, KernelContext_0 *kernelContext_54) {
#line 1234
	bool _S373;

#line 1234
	int32_t _S374;

#line 1234
	int32_t mode_2 = int(0);

#line 1234
	int32_t cur_0 = s0_2;

#line 1234
	int32_t sp_32 = int(0);

#line 1234
	int32_t res_2 = int(24);

#line 1239
	for (;;) {
#line 1239
		if ((*(&(kernelContext_54->globalParams_0->R_0)[int(1)])) == int(0)) {
		} else {
#line 1239
			break;
		}

#line 1239
		int32_t sp_33;

#line 1239
		int32_t kk_1;

#line 1239
		int32_t mode_3;

#line 1239
		int32_t cur_1;

#line 1239
		int32_t res_3;

#line 1239
		bool _S375;

#line 1239
		bool _S376;
		if (mode_2 == int(0)) {
#line 1241
			if ((*(&(kernelContext_54->globalParams_0->R_0)[int(2)])) == int(0)) {
#line 1241
				die_0(int(2), kernelContext_54);

				return int(24);
			}
			*(&(kernelContext_54->globalParams_0->R_0)[int(2)]) = *(&(kernelContext_54->globalParams_0->R_0)[int(2)]) - int(1);
			int32_t *_S377 = (&(kernelContext_54->globalParams_0->H_0)[cur_0]);

#line 1246
			int32_t k_6 = *_S377;
			if ((*_S377) == int(1)) {
#line 1247
				_S375 = true;

#line 1247
			} else {
#line 1247
				_S375 = k_6 == int(2);

#line 1247
			}

#line 1247
			if (_S375) {
#line 1247
				_S376 = true;

#line 1247
			} else {
#line 1247
				if (k_6 == int(3)) {
#line 1247
					_S376 = true;

#line 1247
				} else {
#line 1247
					_S376 = k_6 == int(7);

#line 1247
				}

#line 1247
			}

#line 1247
			if (_S376) {
#line 1247
				mode_3 = int(1);

#line 1247
				cur_1 = cur_0;

#line 1247
				sp_33 = sp_32;

#line 1247
				res_3 = cur_0;

#line 1247
			} else {
#line 1247
				bool _S378;

				if (k_6 == int(4)) {
#line 1251
					_S378 = true;

#line 1251
				} else {
#line 1251
					_S378 = k_6 == int(5);

#line 1251
				}

#line 1251
				bool _S379;

#line 1251
				if (_S378) {
#line 1251
					_S379 = true;

#line 1251
				} else {
#line 1251
					_S379 = k_6 == int(9);

#line 1251
				}

#line 1251
				if (_S379) {
#line 1252
					int32_t _S380 = sp_32 + int(3);

#line 1252
					if (_S380 > (*(&(kernelContext_54->globalParams_0->R_0)[int(17)]))) {
#line 1252
						die_0(int(1), kernelContext_54);

						return int(24);
					}
					*(&(kernelContext_54->globalParams_0->C_0)[sp_32]) = k_6;
					*(&(kernelContext_54->globalParams_0->C_0)[sp_32 + int(1)]) = cur_0;
					*(&(kernelContext_54->globalParams_0->C_0)[sp_32 + int(2)]) = int(0);

					int32_t *_S381 = (&(kernelContext_54->globalParams_0->H_0)[cur_0 + int(2)]);

#line 1260
					mode_3 = mode_2;

#line 1260
					cur_1 = *_S381;

#line 1260
					sp_33 = _S380;

#line 1260
					res_3 = res_2;

#line 1251
				} else {
#line 1251
					bool _S382;

#line 1262
					if (k_6 == int(8)) {
#line 1263
						int32_t *_S383 = (&(kernelContext_54->globalParams_0->H_0)[cur_0 + int(6)]);

#line 1263
						int32_t e_5 = *_S383;
						int32_t _S384 = *(&(kernelContext_54->globalParams_0->H_0)[*_S383 + int(1)]);

						int32_t _S385 = cur_0 + int(3);

#line 1266
						if ((*(&(kernelContext_54->globalParams_0->H_0)[_S385])) < int(0)) {
#line 1267
							*(&(kernelContext_54->globalParams_0->H_0)[_S385]) = *(&(kernelContext_54->globalParams_0->H_0)[e_5 + int(7)]);

#line 1266
						}

#line 1266
						sp_33 = int(0);

#line 1266
						mode_3 = mode_2;

#line 1266
						res_3 = res_2;

						for (;;) {
#line 1269
							bool _S386 = sp_33 == int(0);

#line 1269
							_S373 = _S386;

#line 1269
							if (_S386) {
#line 1269
								_S382 = (*(&(kernelContext_54->globalParams_0->H_0)[cur_0 + int(7)])) < (*(&(kernelContext_54->globalParams_0->H_0)[_S385]));

#line 1269
							} else {
#line 1269
								_S382 = false;

#line 1269
							}

#line 1269
							bool _S387;

#line 1269
							if (_S382) {
#line 1269
								_S387 = (*(&(kernelContext_54->globalParams_0->R_0)[int(1)])) == int(0);

#line 1269
							} else {
#line 1269
								_S387 = false;

#line 1269
							}

#line 1269
							if (_S387) {
							} else {
#line 1269
								break;
							}

#line 1270
							int32_t _S388 = cur_0 + int(7);

#line 1270
							int32_t *_S389 = (&(kernelContext_54->globalParams_0->H_0)[_S388]);

#line 1270
							int32_t i_17 = *_S389;
							*(&(kernelContext_54->globalParams_0->H_0)[_S388]) = *_S389 + int(1);

#line 1271
							int32_t _S390 = dup_state_0(*(&(kernelContext_54->globalParams_0->H_0)[cur_0 + int(1)]), kernelContext_54);

							*(&(kernelContext_54->globalParams_0->R_0)[int(6)]) = int(0);
							int32_t sub_4 = *(&(kernelContext_54->globalParams_0->H_0)[_S390]);

#line 1274
							kk_1 = int(0);

#line 1274
							cur_1 = int(1);

							for (;;) {
#line 1277
								bool _S391;

#line 1277
								if (kk_1 < _S384) {
#line 1277
									_S391 = cur_1 == int(1);

#line 1277
								} else {
#line 1277
									_S391 = false;

#line 1277
								}

#line 1277
								if (_S391) {
								} else {
#line 1277
									break;
								}

#line 1277
								int32_t _S392 = copy_term_0(*(&(kernelContext_54->globalParams_0->H_0)[*(&(kernelContext_54->globalParams_0->H_0)[e_5 + int(4)]) + i_17 * _S384 + kk_1]), int(0), _S390, int(0), kernelContext_54);

#line 1277
								int32_t _S393 = unify_0(*(&(kernelContext_54->globalParams_0->H_0)[*(&(kernelContext_54->globalParams_0->H_0)[cur_0 + int(5)]) + kk_1]), _S392, &sub_4, kernelContext_54);

#line 1277
								kk_1 = kk_1 + int(1);

#line 1277
								cur_1 = _S393;

#line 1277
							}

#line 1282
							if (cur_1 == int(1)) {
#line 1283
								*(&(kernelContext_54->globalParams_0->H_0)[_S390]) = sub_4;

#line 1283
								int32_t _S394 = clone_0(cur_0, kernelContext_54);

#line 1283
								int32_t _S395 = sn_0(int(2), kernelContext_54);

								*(&(kernelContext_54->globalParams_0->H_0)[_S395 + int(1)]) = _S390;
								*(&(kernelContext_54->globalParams_0->H_0)[_S395 + int(2)]) = _S394;

#line 1287
								sp_33 = int(1);

#line 1287
								mode_3 = int(1);

#line 1287
								res_3 = _S395;

#line 1282
							}

#line 1269
						}

#line 1293
						if (_S373) {
#line 1293
							int32_t _S396 = clone_0(cur_0, kernelContext_54);

							*(&(kernelContext_54->globalParams_0->H_0)[_S396 + int(3)]) = int(-1);

#line 1295
							int32_t _S397 = wait1_0(e_5, *(&(kernelContext_54->globalParams_0->H_0)[_S385]), _S396, kernelContext_54);

#line 1295
							kk_1 = int(1);

#line 1295
							cur_1 = _S397;

#line 1293
						} else {
#line 1293
							kk_1 = mode_3;

#line 1293
							cur_1 = res_3;

#line 1293
						}

#line 1238
						int32_t _S398 = cur_1;

#line 1238
						mode_3 = kk_1;

#line 1238
						cur_1 = cur_0;

#line 1238
						res_3 = _S398;

#line 1262
					} else {
#line 1300
						if (k_6 == int(6)) {
#line 1301
							int32_t *_S399 = (&(kernelContext_54->globalParams_0->H_0)[cur_0 + int(4)]);

#line 1301
							int32_t rel_4 = *_S399;
							int32_t base_2 = int(5) + int(3) * *_S399;
							int32_t *_S400 = (&(kernelContext_54->globalParams_0->W_0)[base_2]);
							int32_t np_3 = (*_S400) & int(2147483647);
							int32_t ns_1 = *(&(kernelContext_54->globalParams_0->W_0)[base_2 + int(1)]);
							int32_t body_0 = *(&(kernelContext_54->globalParams_0->W_0)[base_2 + int(2)]);
							int32_t args_2 = *(&(kernelContext_54->globalParams_0->H_0)[cur_0 + int(5)]);
							int32_t cst_0 = *(&(kernelContext_54->globalParams_0->H_0)[cur_0 + int(1)]);
							if ((*_S400) < int(0)) {
#line 1309
								int32_t _S401 = table_find_0(rel_4, args_2, np_3, *(&(kernelContext_54->globalParams_0->H_0)[cst_0]), kernelContext_54);

								if (_S401 != int(0)) {
#line 1311
									int32_t _S402 = sn_0(int(8), kernelContext_54);

									*(&(kernelContext_54->globalParams_0->H_0)[_S402 + int(6)]) = _S401;
									*(&(kernelContext_54->globalParams_0->H_0)[_S402 + int(7)]) = int(0);
									*(&(kernelContext_54->globalParams_0->H_0)[_S402 + int(5)]) = args_2;
									*(&(kernelContext_54->globalParams_0->H_0)[_S402 + int(1)]) = cst_0;
									*(&(kernelContext_54->globalParams_0->H_0)[_S402 + int(3)]) = int(-1);

#line 1317
									cur_1 = _S402;

#line 1311
								} else {
#line 1311
									int32_t _S403 = alloc_0(int(10), kernelContext_54);

#line 1321
									*(&(kernelContext_54->globalParams_0->H_0)[_S403]) = rel_4;
									*(&(kernelContext_54->globalParams_0->H_0)[_S403 + int(1)]) = np_3;

#line 1322
									int32_t _S404 = key_copy_0(kernelContext_54);

									*(&(kernelContext_54->globalParams_0->H_0)[_S403 + int(2)]) = _S404;
									*(&(kernelContext_54->globalParams_0->H_0)[_S403 + int(3)]) = *(&(kernelContext_54->globalParams_0->R_0)[int(4)]);
									*(&(kernelContext_54->globalParams_0->H_0)[_S403 + int(4)]) = int(0);
									*(&(kernelContext_54->globalParams_0->H_0)[_S403 + int(5)]) = int(0);
									*(&(kernelContext_54->globalParams_0->H_0)[_S403 + int(6)]) = int(0);
									*(&(kernelContext_54->globalParams_0->H_0)[_S403 + int(7)]) = int(0);
									*(&(kernelContext_54->globalParams_0->H_0)[_S403 + int(8)]) = int(0);
									*(&(kernelContext_54->globalParams_0->H_0)[_S403 + int(9)]) = *(&(kernelContext_54->globalParams_0->R_0)[int(3)]);
									*(&(kernelContext_54->globalParams_0->R_0)[int(3)]) = _S403;

#line 1332
									key_put_0(rel_4, _S403, kernelContext_54);

#line 1332
									int32_t _S405 = alloc_0(ns_1 + int(1), kernelContext_54);

#line 1332
									int32_t _S406 = dup_state_0(cst_0, kernelContext_54);

#line 1332
									res_3 = int(0);

#line 1337
									for (;;) {
#line 1337
										if (res_3 < ns_1) {
#line 1337
											_S382 = (*(&(kernelContext_54->globalParams_0->R_0)[int(1)])) == int(0);

#line 1337
										} else {
#line 1337
											_S382 = false;

#line 1337
										}

#line 1337
										if (_S382) {
										} else {
#line 1337
											break;
										}

#line 1338
										if (res_3 < np_3) {
#line 1339
											*(&(kernelContext_54->globalParams_0->H_0)[_S405 + res_3]) = *(&(kernelContext_54->globalParams_0->H_0)[args_2 + res_3]);

#line 1338
										} else {
#line 1338
											int32_t _S407 = mk_0(int(1), kernelContext_54);

											int32_t _S408 = _S406 + int(1);

#line 1342
											*(&(kernelContext_54->globalParams_0->H_0)[_S407 + int(1)]) = *(&(kernelContext_54->globalParams_0->H_0)[_S408]);
											*(&(kernelContext_54->globalParams_0->H_0)[_S408]) = *(&(kernelContext_54->globalParams_0->H_0)[_S408]) + int(1);
											*(&(kernelContext_54->globalParams_0->H_0)[_S405 + res_3]) = _S407;

#line 1338
										}

#line 1338
										res_3 = res_3 + int(1);

#line 1337
									}

#line 1337
									int32_t _S409 = sn_0(int(9), kernelContext_54);

#line 1337
									int32_t _S410 = eval_0(body_0, _S405, _S406, kernelContext_54);

#line 1350
									*(&(kernelContext_54->globalParams_0->H_0)[_S409 + int(2)]) = _S410;
									*(&(kernelContext_54->globalParams_0->H_0)[_S409 + int(6)]) = _S403;
									*(&(kernelContext_54->globalParams_0->H_0)[_S409 + int(5)]) = args_2;

#line 1352
									cur_1 = _S409;

#line 1311
								}

#line 1309
							} else {
#line 1309
								int32_t _S411 = alloc_0(ns_1 + int(1), kernelContext_54);

#line 1309
								int32_t _S412 = dup_state_0(cst_0, kernelContext_54);

#line 1309
								res_3 = int(0);

#line 1359
								for (;;) {
#line 1359
									if (res_3 < ns_1) {
#line 1359
										_S382 = (*(&(kernelContext_54->globalParams_0->R_0)[int(1)])) == int(0);

#line 1359
									} else {
#line 1359
										_S382 = false;

#line 1359
									}

#line 1359
									if (_S382) {
									} else {
#line 1359
										break;
									}

#line 1360
									if (res_3 < np_3) {
#line 1361
										*(&(kernelContext_54->globalParams_0->H_0)[_S411 + res_3]) = *(&(kernelContext_54->globalParams_0->H_0)[args_2 + res_3]);

#line 1360
									} else {
#line 1360
										int32_t _S413 = mk_0(int(1), kernelContext_54);

										int32_t _S414 = _S412 + int(1);

#line 1364
										*(&(kernelContext_54->globalParams_0->H_0)[_S413 + int(1)]) = *(&(kernelContext_54->globalParams_0->H_0)[_S414]);
										*(&(kernelContext_54->globalParams_0->H_0)[_S414]) = *(&(kernelContext_54->globalParams_0->H_0)[_S414]) + int(1);
										*(&(kernelContext_54->globalParams_0->H_0)[_S411 + res_3]) = _S413;

#line 1360
									}

#line 1360
									res_3 = res_3 + int(1);

#line 1359
								}

#line 1359
								int32_t _S415 = eval_0(body_0, _S411, _S412, kernelContext_54);

#line 1359
								cur_1 = _S415;

#line 1309
							}

#line 1300
						} else {
#line 1300
							die_0(int(4), kernelContext_54);

#line 1374
							return int(24);
						}

#line 1374
						mode_3 = mode_2;

#line 1374
						res_3 = res_2;

#line 1262
					}

#line 1262
					sp_33 = sp_32;

#line 1251
				}

#line 1247
			}

#line 1240
		} else {
#line 1380
			if (sp_32 == int(0)) {
#line 1381
				return res_2;
			}
			int32_t sp_34 = sp_32 - int(3);
			int32_t *_S416 = (&(kernelContext_54->globalParams_0->C_0)[sp_34]);

#line 1384
			int32_t fk_1 = *_S416;
			int32_t _S417 = sp_34 + int(1);

#line 1385
			int32_t node_0 = *(&(kernelContext_54->globalParams_0->C_0)[_S417]);
			int32_t _S418 = sp_34 + int(2);

#line 1386
			int32_t saved_0 = *(&(kernelContext_54->globalParams_0->C_0)[_S418]);

			int32_t ak_0 = *(&(kernelContext_54->globalParams_0->H_0)[res_2]);
			if ((*_S416) == int(4)) {
#line 1390
				if (ak_0 == int(1)) {
#line 1391
					int32_t *_S419 = (&(kernelContext_54->globalParams_0->H_0)[node_0 + int(3)]);

#line 1391
					mode_3 = int(0);

#line 1391
					cur_1 = *_S419;

#line 1391
					sp_33 = sp_34;

#line 1391
					res_3 = res_2;

#line 1390
				} else {
					if (ak_0 == int(7)) {
#line 1394
						int32_t _S420 = wait_resume_0(res_2, kernelContext_54);

						if (_S420 != int(0)) {
#line 1396
							int32_t _S421 = mplus_0(*(&(kernelContext_54->globalParams_0->H_0)[node_0 + int(3)]), _S420, kernelContext_54);

#line 1396
							int32_t _S422 = imm_0(_S421, kernelContext_54);

#line 1396
							mode_3 = mode_2;

#line 1396
							cur_1 = cur_0;

#line 1396
							sp_33 = sp_34;

#line 1396
							res_3 = _S422;

#line 1396
						} else {
							int32_t _S423 = sp_34 + int(3);

#line 1399
							if (_S423 > (*(&(kernelContext_54->globalParams_0->R_0)[int(17)]))) {
#line 1399
								die_0(int(1), kernelContext_54);

								return int(24);
							}
							*(&(kernelContext_54->globalParams_0->C_0)[sp_34]) = int(20);
							*(&(kernelContext_54->globalParams_0->C_0)[_S417]) = node_0;
							*(&(kernelContext_54->globalParams_0->C_0)[_S418]) = res_2;

							int32_t *_S424 = (&(kernelContext_54->globalParams_0->H_0)[node_0 + int(3)]);

#line 1407
							mode_3 = int(0);

#line 1407
							cur_1 = *_S424;

#line 1407
							sp_33 = _S423;

#line 1407
							res_3 = res_2;

#line 1396
						}

#line 1394
					} else {
#line 1411
						if (ak_0 == int(3)) {
#line 1412
							int32_t _S425 = res_2 + int(2);

#line 1412
							int32_t x_6 = *(&(kernelContext_54->globalParams_0->H_0)[_S425]);
							int32_t _S426 = node_0 + int(3);

#line 1413
							int32_t b_6 = *(&(kernelContext_54->globalParams_0->H_0)[_S426]);
							if (((*(&(kernelContext_54->globalParams_0->R_0)[int(14)])) & int(1)) == int(0)) {
#line 1415
								*(&(kernelContext_54->globalParams_0->H_0)[node_0 + int(2)]) = b_6;
								*(&(kernelContext_54->globalParams_0->H_0)[_S426]) = x_6;

#line 1414
							} else {
								*(&(kernelContext_54->globalParams_0->H_0)[node_0 + int(2)]) = x_6;
								*(&(kernelContext_54->globalParams_0->H_0)[_S426]) = b_6;

#line 1414
							}

#line 1421
							*(&(kernelContext_54->globalParams_0->H_0)[_S425]) = node_0;

#line 1411
						} else {
#line 1424
							int32_t _S427 = res_2 + int(2);

#line 1424
							*(&(kernelContext_54->globalParams_0->H_0)[node_0 + int(2)]) = *(&(kernelContext_54->globalParams_0->H_0)[_S427]);
							*(&(kernelContext_54->globalParams_0->H_0)[_S427]) = node_0;

#line 1411
						}

#line 1411
						mode_3 = mode_2;

#line 1411
						cur_1 = cur_0;

#line 1411
						sp_33 = sp_34;

#line 1411
						res_3 = res_2;

#line 1394
					}

#line 1390
				}

#line 1389
			} else {
#line 1431
				if (fk_1 == int(20)) {
#line 1432
					if (ak_0 == int(7)) {
#line 1432
						int32_t _S428 = wait_merge_0(res_2, saved_0, kernelContext_54);

#line 1432
						res_3 = _S428;

#line 1432
					} else {
						if (ak_0 == int(1)) {
#line 1435
							res_3 = saved_0;

#line 1435
						} else {
							if (ak_0 == int(3)) {
#line 1439
								*(&(kernelContext_54->globalParams_0->H_0)[node_0 + int(2)]) = saved_0;
								int32_t _S429 = res_2 + int(2);

#line 1440
								*(&(kernelContext_54->globalParams_0->H_0)[node_0 + int(3)]) = *(&(kernelContext_54->globalParams_0->H_0)[_S429]);
								*(&(kernelContext_54->globalParams_0->H_0)[_S429]) = node_0;

#line 1438
							} else {
								int32_t _S430 = res_2 + int(2);

#line 1444
								*(&(kernelContext_54->globalParams_0->H_0)[node_0 + int(2)]) = *(&(kernelContext_54->globalParams_0->H_0)[_S430]);
								*(&(kernelContext_54->globalParams_0->H_0)[node_0 + int(3)]) = saved_0;
								*(&(kernelContext_54->globalParams_0->H_0)[_S430]) = node_0;

#line 1438
							}

#line 1438
							res_3 = res_2;

#line 1435
						}

#line 1432
					}

#line 1432
					mode_3 = mode_2;

#line 1432
					cur_1 = cur_0;

#line 1431
				} else {
#line 1452
					if (fk_1 == int(5)) {
#line 1453
						int32_t g_4 = *(&(kernelContext_54->globalParams_0->H_0)[node_0 + int(1)]);
						int32_t f_4 = *(&(kernelContext_54->globalParams_0->H_0)[node_0 + int(3)]);
						if (ak_0 == int(1)) {
#line 1455
							mode_3 = mode_2;

#line 1455
							cur_1 = cur_0;

#line 1455
							res_3 = int(24);

#line 1455
						} else {
							if (ak_0 == int(3)) {
#line 1459
								int32_t _S431 = res_2 + int(2);

#line 1459
								*(&(kernelContext_54->globalParams_0->H_0)[node_0 + int(2)]) = *(&(kernelContext_54->globalParams_0->H_0)[_S431]);
								*(&(kernelContext_54->globalParams_0->H_0)[_S431]) = node_0;

#line 1460
								mode_3 = mode_2;

#line 1460
								cur_1 = cur_0;

#line 1460
								res_3 = res_2;

#line 1458
							} else {
								if (ak_0 == int(7)) {
#line 1463
									int32_t _S432 = wait_resume_0(res_2, kernelContext_54);

									if (_S432 != int(0)) {
#line 1465
										int32_t _S433 = bind_0(_S432, g_4, f_4, kernelContext_54);

#line 1465
										int32_t _S434 = imm_0(_S433, kernelContext_54);

#line 1465
										res_3 = _S434;

#line 1465
									} else {
#line 1465
										int32_t _S435 = wait_map_0(res_2, int(5), g_4, f_4, int(0), kernelContext_54);

#line 1465
										res_3 = _S435;

#line 1465
									}

#line 1465
									mode_3 = mode_2;

#line 1465
									cur_1 = cur_0;

#line 1463
								} else {
#line 1463
									int32_t _S436 = eval_0(g_4, f_4, *(&(kernelContext_54->globalParams_0->H_0)[res_2 + int(1)]), kernelContext_54);

#line 1472
									int32_t _S437 = res_2 + int(2);

#line 1472
									*(&(kernelContext_54->globalParams_0->H_0)[node_0 + int(2)]) = *(&(kernelContext_54->globalParams_0->H_0)[_S437]);

#line 1472
									res_3 = int(0);

									for (;;) {
#line 1474
										if (res_3 < int(4)) {
										} else {
#line 1474
											break;
										}

#line 1475
										*(&(kernelContext_54->globalParams_0->H_0)[res_2 + res_3]) = int(0);

#line 1475
										res_3 = res_3 + int(1);

#line 1474
									}

									*(&(kernelContext_54->globalParams_0->H_0)[res_2]) = int(4);
									*(&(kernelContext_54->globalParams_0->H_0)[_S437]) = _S436;
									*(&(kernelContext_54->globalParams_0->H_0)[res_2 + int(3)]) = node_0;

#line 1480
									mode_3 = int(0);

#line 1480
									cur_1 = res_2;

#line 1480
									res_3 = res_2;

#line 1463
								}

#line 1458
							}

#line 1455
						}

#line 1452
					} else {
#line 1487
						if (ak_0 == int(1)) {
#line 1487
							mode_3 = mode_2;

#line 1487
							cur_1 = cur_0;

#line 1487
							res_3 = int(24);

#line 1487
						} else {
							if (ak_0 == int(3)) {
#line 1490
								int32_t _S438 = clone_0(node_0, kernelContext_54);

								*(&(kernelContext_54->globalParams_0->H_0)[_S438 + int(2)]) = *(&(kernelContext_54->globalParams_0->H_0)[res_2 + int(2)]);

#line 1492
								int32_t _S439 = imm_0(_S438, kernelContext_54);

#line 1492
								mode_3 = mode_2;

#line 1492
								cur_1 = cur_0;

#line 1492
								res_3 = _S439;

#line 1490
							} else {
								if (ak_0 == int(7)) {
#line 1495
									int32_t _S440 = wait_resume_0(res_2, kernelContext_54);

									if (_S440 != int(0)) {
#line 1497
										int32_t _S441 = clone_0(node_0, kernelContext_54);

										*(&(kernelContext_54->globalParams_0->H_0)[_S441 + int(2)]) = _S440;

#line 1499
										int32_t _S442 = imm_0(_S441, kernelContext_54);

#line 1499
										res_3 = _S442;

#line 1497
									} else {
#line 1497
										int32_t _S443 = wait_map_0(res_2, int(9), int(0), *(&(kernelContext_54->globalParams_0->H_0)[node_0 + int(5)]), *(&(kernelContext_54->globalParams_0->H_0)[node_0 + int(6)]), kernelContext_54);

#line 1497
										res_3 = _S443;

#line 1497
									}

#line 1497
									mode_3 = mode_2;

#line 1497
									cur_1 = cur_0;

#line 1495
								} else {
#line 1495
									int32_t _S444 = clone_0(node_0, kernelContext_54);

#line 1506
									*(&(kernelContext_54->globalParams_0->H_0)[_S444 + int(2)]) = *(&(kernelContext_54->globalParams_0->H_0)[res_2 + int(2)]);
									int32_t *_S445 = (&(kernelContext_54->globalParams_0->H_0)[node_0 + int(6)]);

#line 1507
									int32_t e_6 = *_S445;
									int32_t *_S446 = (&(kernelContext_54->globalParams_0->H_0)[*_S445 + int(1)]);

#line 1508
									int32_t n_9 = *_S446;
									int32_t *_S447 = (&(kernelContext_54->globalParams_0->H_0)[res_2 + int(1)]);

#line 1509
									int32_t ast_0 = *_S447;
									int32_t *_S448 = (&(kernelContext_54->globalParams_0->H_0)[*_S447]);

#line 1510
									int32_t asub_0 = *_S448;
									int32_t _S449 = node_0 + int(5);

#line 1511
									key_args_0(*(&(kernelContext_54->globalParams_0->H_0)[_S449]), *_S446, *_S448, kernelContext_54);

#line 1511
									sp_33 = int(0);

#line 1511
									kk_1 = int(0);

									for (;;) {
#line 1514
										int32_t _S450 = e_6 + int(7);

#line 1514
										_S374 = _S450;

#line 1514
										if (sp_33 < (*(&(kernelContext_54->globalParams_0->H_0)[_S450]))) {
#line 1514
											_S375 = kk_1 == int(0);

#line 1514
										} else {
#line 1514
											_S375 = false;

#line 1514
										}

#line 1514
										if (_S375) {
										} else {
#line 1514
											break;
										}

#line 1515
										if (((*(&(kernelContext_54->globalParams_0->R_0)[int(14)])) & int(16)) == int(0)) {
#line 1515
											int32_t _S451 = answer_eq_0(e_6, sp_33, kernelContext_54);

#line 1515
											kk_1 = _S451;

#line 1515
										}

#line 1515
										sp_33 = sp_33 + int(1);

#line 1514
									}

#line 1520
									if (kk_1 == int(1)) {
#line 1520
										mode_3 = int(0);

#line 1520
										cur_1 = _S444;

#line 1520
										res_3 = res_2;

#line 1520
									} else {
										int32_t _S452 = e_6 + int(8);

#line 1524
										if ((*(&(kernelContext_54->globalParams_0->H_0)[_S374])) == (*(&(kernelContext_54->globalParams_0->H_0)[_S452]))) {
#line 1525
											if ((*(&(kernelContext_54->globalParams_0->H_0)[_S452])) != int(0)) {
#line 1525
												mode_3 = *(&(kernelContext_54->globalParams_0->H_0)[_S452]) * int(2);

#line 1525
											} else {
#line 1525
												mode_3 = int(8);

#line 1525
											}
											if (n_9 != int(0)) {
#line 1526
												cur_1 = n_9;

#line 1526
											} else {
#line 1526
												cur_1 = int(1);

#line 1526
											}

#line 1526
											int32_t _S453 = alloc_0(mode_3 * cur_1, kernelContext_54);

#line 1526
											res_3 = int(0);

											for (;;) {
#line 1529
												if (res_3 < (*(&(kernelContext_54->globalParams_0->H_0)[_S374]) * n_9)) {
#line 1529
													_S376 = (*(&(kernelContext_54->globalParams_0->R_0)[int(1)])) == int(0);

#line 1529
												} else {
#line 1529
													_S376 = false;

#line 1529
												}

#line 1529
												if (_S376) {
												} else {
#line 1529
													break;
												}

#line 1530
												*(&(kernelContext_54->globalParams_0->H_0)[_S453 + res_3]) = *(&(kernelContext_54->globalParams_0->H_0)[*(&(kernelContext_54->globalParams_0->H_0)[e_6 + int(4)]) + res_3]);

#line 1530
												res_3 = res_3 + int(1);

#line 1529
											}

											*(&(kernelContext_54->globalParams_0->H_0)[e_6 + int(4)]) = _S453;
											*(&(kernelContext_54->globalParams_0->H_0)[_S452]) = mode_3;

#line 1524
										}

#line 1536
										*(&(kernelContext_54->globalParams_0->R_0)[int(6)]) = int(0);

#line 1536
										res_3 = int(0);

										for (;;) {
#line 1538
											if (res_3 < n_9) {
#line 1538
												_S376 = (*(&(kernelContext_54->globalParams_0->R_0)[int(1)])) == int(0);

#line 1538
											} else {
#line 1538
												_S376 = false;

#line 1538
											}

#line 1538
											if (_S376) {
											} else {
#line 1538
												break;
											}

#line 1538
											int32_t _S454 = copy_term_0(*(&(kernelContext_54->globalParams_0->H_0)[*(&(kernelContext_54->globalParams_0->H_0)[_S449]) + res_3]), asub_0, ast_0, int(1), kernelContext_54);

											*(&(kernelContext_54->globalParams_0->H_0)[*(&(kernelContext_54->globalParams_0->H_0)[e_6 + int(4)]) + *(&(kernelContext_54->globalParams_0->H_0)[_S374]) * n_9 + res_3]) = _S454;

#line 1540
											res_3 = res_3 + int(1);

#line 1538
										}

#line 1543
										*(&(kernelContext_54->globalParams_0->H_0)[_S374]) = *(&(kernelContext_54->globalParams_0->H_0)[_S374]) + int(1);

#line 1543
										int32_t _S455 = sn_0(int(2), kernelContext_54);

										*(&(kernelContext_54->globalParams_0->H_0)[_S455 + int(1)]) = ast_0;
										*(&(kernelContext_54->globalParams_0->H_0)[_S455 + int(2)]) = _S444;

#line 1546
										mode_3 = mode_2;

#line 1546
										cur_1 = cur_0;

#line 1546
										res_3 = _S455;

#line 1520
									}

#line 1495
								}

#line 1490
							}

#line 1487
						}

#line 1452
					}

#line 1431
				}

#line 1431
				sp_33 = sp_34;

#line 1389
			}

#line 1240
		}

#line 1240
		mode_2 = mode_3;

#line 1240
		cur_0 = cur_1;

#line 1240
		sp_32 = sp_33;

#line 1240
		res_2 = res_3;

#line 1239
	}

#line 1557
	return int(24);
}

#line 2085
void _main_0(void *_S456, void *entryPointParams_0, void *globalParams_1) {
#line 2085
	KernelContext_0 kernelContext_55;

#line 2085
	(&kernelContext_55)->globalParams_0 = (slang_bit_cast<GlobalParams_0 *>(globalParams_1));
	int32_t *_S457 = (&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(7)]);

#line 2086
	int32_t cmd_0 = *_S457;

#line 2086
	int32_t i_18;

#line 2086
	bool _S458;
	if ((*_S457) == int(1)) {
#line 2088
		*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(0)]) = *(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(8)]);
		*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(1)]) = int(0);
		*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(2)]) = int(200000000);
		*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(24)]) = int(0);
		*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(3)]) = int(0);
		*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(4)]) = int(0);
		*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(5)]) = int(0);
		*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(6)]) = int(0);

#line 2095
		i_18 = int(0);

		for (;;) {
#line 2097
			if (i_18 < int(64)) {
			} else {
#line 2097
				break;
			}

#line 2098
			*(&((&kernelContext_55)->globalParams_0->H_0)[i_18]) = int(0);

#line 2098
			i_18 = i_18 + int(1);

#line 2097
		}

		*(&((&kernelContext_55)->globalParams_0->H_0)[int(16)]) = int(6);
		*(&((&kernelContext_55)->globalParams_0->H_0)[int(24)]) = int(1);
		*(&((&kernelContext_55)->globalParams_0->H_0)[int(40)]) = int(1);
		int32_t *_S459 = (&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(34)]);

#line 2104
		int32_t _S460 = alloc_0(*(&((&kernelContext_55)->globalParams_0->W_0)[int(3)]) + int(1), &kernelContext_55);

#line 2104
		*_S459 = _S460;

#line 2104
		i_18 = int(0);

		for (;;) {
#line 2106
			if (i_18 < (*(&((&kernelContext_55)->globalParams_0->W_0)[int(3)]))) {
#line 2106
				_S458 = (*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(1)])) == int(0);

#line 2106
			} else {
#line 2106
				_S458 = false;

#line 2106
			}

#line 2106
			if (_S458) {
			} else {
#line 2106
				break;
			}

#line 2106
			int32_t _S461 = konst_new_0(i_18, &kernelContext_55);

			*(&((&kernelContext_55)->globalParams_0->H_0)[*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(34)]) + i_18]) = _S461;

#line 2108
			i_18 = i_18 + int(1);

#line 2106
		}

#line 2106
		int32_t _S462 = alloc_0(int(4), &kernelContext_55);

#line 2112
		*(&((&kernelContext_55)->globalParams_0->H_0)[_S462]) = int(40);
		*(&((&kernelContext_55)->globalParams_0->H_0)[_S462 + int(1)]) = int(0);
		*(&((&kernelContext_55)->globalParams_0->H_0)[_S462 + int(2)]) = int(0);
		*(&((&kernelContext_55)->globalParams_0->H_0)[_S462 + int(3)]) = int(0);
		*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(12)]) = _S462;

#line 2087
	} else {
#line 2118
		if (cmd_0 == int(5)) {
#line 2118
			reroot_0(*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(8)]), &kernelContext_55);

#line 2118
		} else {
			if (cmd_0 == int(6)) {
#line 2122
				*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(24)]) = int(1);
				*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(28)]) = int(0);
				*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(29)]) = int(0);
				*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(26)]) = int(0);
				*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(27)]) = int(0);
				*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(36)]) = *(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(0)]);
				*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(38)]) = int(65536);
				*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(31)]) = int(0);
				int32_t *_S463 = (&((&kernelContext_55)->globalParams_0->W_0)[int(6)]);

#line 2130
				int32_t ns_2 = *_S463;

#line 2130
				int32_t _S464 = alloc_0(*_S463 + int(1), &kernelContext_55);

				*(&((&kernelContext_55)->globalParams_0->H_0)[_S464]) = *_S463;
				int32_t f_5 = _S464 + int(1);

#line 2133
				i_18 = int(0);

				for (;;) {
#line 2135
					if (i_18 < ns_2) {
#line 2135
						_S458 = (*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(1)])) == int(0);

#line 2135
					} else {
#line 2135
						_S458 = false;

#line 2135
					}

#line 2135
					if (_S458) {
					} else {
#line 2135
						break;
					}

#line 2135
					int32_t _S465 = mk_0(int(1), &kernelContext_55);

					*(&((&kernelContext_55)->globalParams_0->H_0)[_S465 + int(1)]) = i_18;
					*(&((&kernelContext_55)->globalParams_0->H_0)[f_5 + i_18]) = _S465;

#line 2138
					i_18 = i_18 + int(1);

#line 2135
				}

#line 2141
				*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(37)]) = ns_2;
				int32_t *_S466 = (&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(25)]);

#line 2142
				int32_t _S467 = push_0(*(&((&kernelContext_55)->globalParams_0->W_0)[int(7)]), f_5, int(0), &kernelContext_55);

#line 2142
				*_S466 = _S467;

#line 2142
				int32_t _S468 = dfs_0(int(0), &kernelContext_55);

#line 2121
			} else {
#line 2145
				if (cmd_0 == int(7)) {
#line 2145
					int32_t _S469 = dfs_0(int(1), &kernelContext_55);

#line 2145
				} else {
					if (cmd_0 == int(2)) {
#line 2148
						int32_t _S470 = sn_0(int(6), &kernelContext_55);

						*(&((&kernelContext_55)->globalParams_0->H_0)[_S470 + int(4)]) = *(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(8)]);
						*(&((&kernelContext_55)->globalParams_0->H_0)[_S470 + int(5)]) = *(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(9)]);
						*(&((&kernelContext_55)->globalParams_0->H_0)[_S470 + int(1)]) = *(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(10)]);
						int32_t *_S471 = (&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(13)]);

#line 2153
						int32_t _S472 = imm_0(_S470, &kernelContext_55);

#line 2153
						*_S471 = _S472;

#line 2148
					} else {
#line 2155
						if (cmd_0 == int(3)) {
#line 2156
							int32_t _S473 = *(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(13)]);
							*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(11)]) = int(0);

#line 2157
							i_18 = int(1);

#line 2157
							int32_t s_9 = _S473;

							for (;;) {
#line 2159
								if (i_18 == int(1)) {
#line 2159
									_S458 = (*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(1)])) == int(0);

#line 2159
								} else {
#line 2159
									_S458 = false;

#line 2159
								}

#line 2159
								if (_S458) {
								} else {
#line 2159
									break;
								}

#line 2159
								int32_t _S474 = whnf_0(s_9, &kernelContext_55);

								int32_t *_S475 = (&((&kernelContext_55)->globalParams_0->H_0)[_S474]);

#line 2161
								int32_t k_7 = *_S475;

#line 2161
								int32_t go_8;

#line 2161
								int32_t s_10;
								if ((*_S475) == int(1)) {
#line 2162
									go_8 = int(0);

#line 2162
									s_10 = _S474;

#line 2162
								} else {
									if (k_7 == int(3)) {
#line 2166
										int32_t *_S476 = (&((&kernelContext_55)->globalParams_0->H_0)[_S474 + int(2)]);

#line 2166
										go_8 = i_18;

#line 2166
										s_10 = *_S476;

#line 2165
									} else {
										if (k_7 == int(7)) {
#line 2168
											int32_t _S477 = wait_resume_0(_S474, &kernelContext_55);

											if (_S477 == int(0)) {
#line 2170
												go_8 = int(0);

#line 2170
												s_10 = _S474;

#line 2170
											} else {
#line 2170
												go_8 = i_18;

#line 2170
												s_10 = _S477;

#line 2170
											}

#line 2168
										} else {
#line 2176
											*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(12)]) = *(&((&kernelContext_55)->globalParams_0->H_0)[_S474 + int(1)]);
											*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(13)]) = *(&((&kernelContext_55)->globalParams_0->H_0)[_S474 + int(2)]);
											*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(11)]) = int(1);

#line 2178
											go_8 = int(0);

#line 2178
											s_10 = _S474;

#line 2168
										}

#line 2165
									}

#line 2162
								}

#line 2162
								i_18 = go_8;

#line 2162
								s_9 = s_10;

#line 2159
							}

#line 2155
						} else {
#line 2185
							int32_t sub_5 = *(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(10)]);
							int32_t *_S478 = (&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(11)]);

#line 2186
							int32_t _S479 = unify_0(*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(8)]), *(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(9)]), &sub_5, &kernelContext_55);

#line 2186
							*_S478 = _S479;
							*(&((slang_bit_cast<GlobalParams_0 *>(globalParams_1))->R_0)[int(10)]) = sub_5;

#line 2155
						}

#line 2148
					}

#line 2145
				}

#line 2121
			}

#line 2118
		}

#line 2087
	}

#line 2194
	return;
}

// [numthreads(1, 1, 1)]
SLANG_PRELUDE_EXPORT
void main_0_Thread(ComputeThreadVaryingInput *varyingInput, void *entryPointParams, void *globalParams) {
	_main_0(varyingInput, entryPointParams, globalParams);
}
// [numthreads(1, 1, 1)]
SLANG_PRELUDE_EXPORT
void main_0_Group(ComputeVaryingInput *varyingInput, void *entryPointParams, void *globalParams) {
	ComputeThreadVaryingInput threadInput = {};
	threadInput.groupID = varyingInput->startGroupID;
	_main_0(&threadInput, entryPointParams, globalParams);
}
// [numthreads(1, 1, 1)]
SLANG_PRELUDE_EXPORT
void main_0(ComputeVaryingInput *varyingInput, void *entryPointParams, void *globalParams) {
	ComputeVaryingInput vi = *varyingInput;
	ComputeVaryingInput groupVaryingInput = {};
	for (uint32_t z = vi.startGroupID.z; z < vi.endGroupID.z; ++z) {
		groupVaryingInput.startGroupID.z = z;
		for (uint32_t y = vi.startGroupID.y; y < vi.endGroupID.y; ++y) {
			groupVaryingInput.startGroupID.y = y;
			for (uint32_t x = vi.startGroupID.x; x < vi.endGroupID.x; ++x) {
				groupVaryingInput.startGroupID.x = x;
				main_0_Group(&groupVaryingInput, entryPointParams, globalParams);
			}
		}
	}
}
