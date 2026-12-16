[[vk::binding(0, 0)]]
RWStructuredBuffer<int> W;
[[vk::binding(1, 0)]]
RWStructuredBuffer<int> H;
[[vk::binding(2, 0)]]
RWStructuredBuffer<int> R;
[[vk::binding(3, 0)]]
RWStructuredBuffer<int> S;
[[vk::binding(4, 0)]]
RWStructuredBuffer<int> C;
[[vk::binding(5, 0)]]
RWStructuredBuffer<int> EV;
[[vk::binding(6, 0)]]
RWStructuredBuffer<int> K;
[[vk::binding(7, 0)]]
RWStructuredBuffer<int> KV;
[[vk::binding(8, 0)]]
RWStructuredBuffer<int> MP;
[[vk::binding(9, 0)]]
RWStructuredBuffer<int> OC;
[[vk::binding(10, 0)]]
RWStructuredBuffer<int> B;
[[vk::binding(11, 0)]]
RWStructuredBuffer<int> RS;
[[vk::binding(12, 0)]]
RWStructuredBuffer<int> CP;
[[vk::binding(13, 0)]]
RWStructuredBuffer<int> TR;

void die(int code) {
  if ((R[1] == 0)) {
    R[1] = code;
  }
}

int alloc(int n) {
  int t = R[0];
  if (((t + n) > R[15])) {
    die(1);
    return 64;
  }
  R[0] = (t + n);
  return t;
}

int mk(int tag) {
  int t = alloc(4);
  H[t] = tag;
  H[(t + 1)] = 0;
  return t;
}

int64_t ld64(int a) {
  return int64_t((uint64_t(uint(H[a])) | (uint64_t(uint(H[(a + 1)])) << 32)));
}

void st64(int a, int64_t x) {
  H[a] = int(uint(uint64_t(x)));
  H[(a + 1)] = int(uint((uint64_t(x) >> 32)));
}

double ldf(int a) {
  return asdouble(uint(H[a]), uint(H[(a + 1)]));
}

void stf(int a, double x) {
  uint lo;
  uint hi;
  asuint(x, lo, hi);
  H[a] = int(lo);
  H[(a + 1)] = int(hi);
}

void reroot(int v0) {
  if ((H[v0] == 1)) {
    return;
  }
  int sp = 0;
  int x = v0;
  while (((H[x] == 2) && (R[1] == 0))) {
    if ((sp > (R[23] - 1))) {
      die(1);
      return;
    }
    RS[sp] = x;
    sp = (sp + 1);
    x = H[(x + 3)];
  }
  while (((sp > 0) && (R[1] == 0))) {
    sp = (sp - 1);
    int d = RS[sp];
    int r = H[(d + 3)];
    int i = H[(d + 1)];
    int old = B[i];
    B[i] = H[(d + 2)];
    H[r] = 2;
    H[(r + 1)] = i;
    H[(r + 2)] = old;
    H[(r + 3)] = d;
    H[d] = 1;
  }
}

int walk(int t0, int s) {
  if ((s != 0)) {
    reroot(s);
  }
  int t = t0;
  while (((H[t] == 1) && (R[1] == 0))) {
    if (((s == 0) && (R[24] == 0))) {
      return t;
    }
    int id = H[(t + 1)];
    if (((id < 0) || (id > (R[22] - 1)))) {
      return t;
    }
    int b = B[id];
    if ((b == 0)) {
      return t;
    }
    t = b;
  }
  return t;
}

int ext(int s, int x, int t) {
  if (((x < 0) || (x > (R[22] - 1)))) {
    die(1);
    return s;
  }
  if ((R[24] == 1)) {
    if ((R[29] > (R[33] - 1))) {
      die(1);
      return s;
    }
    B[x] = t;
    TR[R[29]] = x;
    R[29] = (R[29] + 1);
    return s;
  }
  reroot(s);
  int n = alloc(4);
  H[n] = 1;
  H[(n + 1)] = 0;
  H[(n + 2)] = 0;
  H[(n + 3)] = 0;
  int old = B[x];
  B[x] = t;
  H[s] = 2;
  H[(s + 1)] = x;
  H[(s + 2)] = old;
  H[(s + 3)] = n;
  return n;
}

int occurs(int vid, int t0, int s) {
  int sp = 1;
  OC[0] = t0;
  while (((sp > 0) && (R[1] == 0))) {
    sp = (sp - 1);
    int t = walk(OC[sp], s);
    if ((H[t] == 1)) {
      if ((H[(t + 1)] == vid)) {
        return 1;
      }
    } else {
      if ((H[t] == 7)) {
        if (((sp + 2) > R[21])) {
          die(1);
          return 1;
        }
        OC[sp] = H[(t + 3)];
        OC[(sp + 1)] = H[(t + 2)];
        sp = (sp + 2);
      }
    }
  }
  return 0;
}

int unify(int u0, int v0, inout int s) {
  int sp = 1;
  S[0] = u0;
  S[1] = v0;
  while (((sp > 0) && (R[1] == 0))) {
    sp = (sp - 1);
    int u = walk(S[(2 * sp)], s);
    int w = walk(S[((2 * sp) + 1)], s);
    int tu = H[u];
    int tw = H[w];
    if ((((tu == 1) && (tw == 1)) && (H[(u + 1)] == H[(w + 1)]))) {

    } else {
      if ((tu == 1)) {
        if (((tw == 7) && (occurs(H[(u + 1)], w, s) == 1))) {
          return 0;
        }
        s = ext(s, H[(u + 1)], w);
      } else {
        if ((tw == 1)) {
          if (((tu == 7) && (occurs(H[(w + 1)], u, s) == 1))) {
            return 0;
          }
          s = ext(s, H[(w + 1)], u);
        } else {
          if ((tu != tw)) {
            return 0;
          } else {
            if (((tu == 2) || (tu == 3))) {
              if (((H[(u + 2)] != H[(w + 2)]) || (H[(u + 3)] != H[(w + 3)]))) {
                return 0;
              }
            } else {
              if (((tu == 4) || (tu == 5))) {
                if ((H[(u + 1)] != H[(w + 1)])) {
                  return 0;
                }
              } else {
                if ((tu == 7)) {
                  if ((((2 * sp) + 4) > R[16])) {
                    die(1);
                    return 0;
                  }
                  if (((R[14] & 2) == 0)) {
                    S[(2 * sp)] = H[(u + 3)];
                    S[((2 * sp) + 1)] = H[(w + 3)];
                    S[((2 * sp) + 2)] = H[(u + 2)];
                    S[((2 * sp) + 3)] = H[(w + 2)];
                  } else {
                    S[(2 * sp)] = H[(u + 2)];
                    S[((2 * sp) + 1)] = H[(w + 2)];
                    S[((2 * sp) + 2)] = H[(u + 3)];
                    S[((2 * sp) + 3)] = H[(w + 3)];
                  }
                  sp = (sp + 2);
                }
              }
            }
          }
        }
      }
    }
  }
  return 1;
}

int konst_new(int i) {
  int k = ((5 + (3 * W[1])) + (3 * i));
  int kind = W[k];
  int t = 0;
  if ((kind == 1)) {
    t = mk(2);
    H[(t + 2)] = W[(k + 1)];
    H[(t + 3)] = W[(k + 2)];
  } else {
    if ((kind == 2)) {
      t = mk(3);
      H[(t + 2)] = W[(k + 1)];
      H[(t + 3)] = W[(k + 2)];
    } else {
      if ((kind == 3)) {
        t = mk(4);
        H[(t + 1)] = ((W[(k + 1)] != 0) ? 1 : 0);
      } else {
        t = mk(5);
        H[(t + 1)] = W[(k + 1)];
      }
    }
  }
  return t;
}

int konst(int i) {
  return H[(R[34] + i)];
}

int inst(inout int pc, int frame) {
  int sp = 1;
  S[0] = 8;
  while (((sp > 0) && (R[1] == 0))) {
    sp = (sp - 1);
    int hole = S[sp];
    int k = W[pc];
    pc = (pc + 1);
    int t = 16;
    if ((k == 1)) {
      t = H[(frame + W[pc])];
      pc = (pc + 1);
    } else {
      if ((k == 2)) {
        t = konst(W[pc]);
        pc = (pc + 1);
      } else {
        if ((k == 4)) {
          t = 16;
        } else {
          if (((sp + 2) > R[16])) {
            die(1);
            return 16;
          }
          t = mk(7);
          S[sp] = (t + 3);
          S[(sp + 1)] = (t + 2);
          sp = (sp + 2);
        }
      }
    }
    H[hole] = t;
  }
  return H[8];
}

void skip_term(inout int pc) {
  int pending = 1;
  while ((pending > 0)) {
    pending = (pending - 1);
    int k = W[pc];
    pc = (pc + 1);
    if (((k == 1) || (k == 2))) {
      pc = (pc + 1);
    } else {
      if ((k == 3)) {
        pending = (pending + 2);
      }
    }
  }
}

int skip_goal(int pc0) {
  int pc = pc0;
  int pending = 1;
  while (((pending > 0) && (R[1] == 0))) {
    pending = (pending - 1);
    int op = W[pc];
    pc = (pc + 1);
    if (((op == 1) || (op == 2))) {

    } else {
      if (((op == 3) || (op == 4))) {
        skip_term(pc);
        skip_term(pc);
      } else {
        if (((op == 5) || (op == 6))) {
          pc = ((pc + 1) + W[pc]);
          pending = (pending + 1);
        } else {
          if (((op == 7) || (op == 9))) {
            pc = (pc + 1);
            int m = W[pc];
            pc = (pc + 1);
            while ((m > 0)) {
              m = (m - 1);
              skip_term(pc);
            }
          } else {
            if ((op == 8)) {
              pc = (pc + 1);
              skip_term(pc);
              skip_term(pc);
              skip_term(pc);
            } else {
              if (((op == 10) || (op == 11))) {
                pc = (pc + 1);
                skip_term(pc);
              } else {
                die(3);
                return pc;
              }
            }
          }
        }
      }
    }
  }
  return pc;
}

int ssz(int k) {
  return ((k == 7) ? 10 : ((k == 8) ? 8 : ((k == 9) ? 7 : ((k == 6) ? 6 : ((k == 3) ? 3 : 4)))));
}

int sn(int kind) {
  int z = ssz(kind);
  int s = alloc(z);
  int i = 0;
  while ((i < z)) {
    H[(s + i)] = 0;
    i = (i + 1);
  }
  H[s] = kind;
  return s;
}

int clone(int src) {
  int z = ssz(H[src]);
  int s = alloc(z);
  cp(s, src, z);
  return s;
}

int ground(int t0, int base) {
  if ((H[t0] != 7)) {
    return ((H[t0] == 1) ? 2 : 1);
  }
  if ((H[(t0 + 1)] != 0)) {
    return H[(t0 + 1)];
  }
  int sp = base;
  S[sp] = t0;
  sp = (sp + 1);
  while (((sp > base) && (R[1] == 0))) {
    int t = S[(sp - 1)];
    int a = ((H[H[(t + 2)]] == 7) ? H[(H[(t + 2)] + 1)] : ((H[H[(t + 2)]] == 1) ? 2 : 1));
    int b = ((H[H[(t + 3)]] == 7) ? H[(H[(t + 3)] + 1)] : ((H[H[(t + 3)]] == 1) ? 2 : 1));
    if (((a == 2) || (b == 2))) {
      H[(t + 1)] = 2;
      sp = (sp - 1);
    } else {
      if (((a == 1) && (b == 1))) {
        H[(t + 1)] = 1;
        sp = (sp - 1);
      } else {
        if (((sp + 2) > R[16])) {
          die(1);
          return 2;
        }
        if ((a == 0)) {
          S[sp] = H[(t + 2)];
          sp = (sp + 1);
        }
        if ((b == 0)) {
          S[sp] = H[(t + 3)];
          sp = (sp + 1);
        }
      }
    }
  }
  return H[(t0 + 1)];
}

void cp(int d, int src, int n) {
  int i = 0;
  while ((i < n)) {
    H[(d + i)] = H[(src + i)];
    i = (i + 1);
  }
}

int unit(int st) {
  int s = sn(2);
  H[(s + 1)] = st;
  H[(s + 2)] = 24;
  return s;
}

int mplus(int a, int b) {
  int s = sn(4);
  H[(s + 2)] = a;
  H[(s + 3)] = b;
  return s;
}

int bind(int a, int g, int f) {
  int s = sn(5);
  H[(s + 2)] = a;
  H[(s + 1)] = g;
  H[(s + 3)] = f;
  return s;
}

int imm(int a) {
  int s = sn(3);
  H[(s + 2)] = a;
  return s;
}

int dup_state(int st) {
  int n = alloc(4);
  cp(n, st, 4);
  return n;
}

int with_sub(int st, int sub) {
  int n = dup_state(st);
  H[n] = sub;
  return n;
}

void kput(int x) {
  if ((R[4] > (R[19] - 1))) {
    die(1);
    return;
  }
  K[R[4]] = x;
  R[4] = (R[4] + 1);
}

void key_term(int t0, int s) {
  int sp = 1;
  S[0] = t0;
  while (((sp > 0) && (R[1] == 0))) {
    sp = (sp - 1);
    int t = walk(S[sp], s);
    int tag = H[t];
    kput(tag);
    if ((tag == 1)) {
      int i = 0;
      while ((((i < R[5]) && (i < 1024)) && (KV[i] != t))) {
        i = (i + 1);
      }
      if ((i == R[5])) {
        if ((i < 1024)) {
          KV[i] = t;
        }
        R[5] = (R[5] + 1);
      }
      kput(i);
    } else {
      if (((tag == 2) || (tag == 3))) {
        kput(H[(t + 2)]);
        kput(H[(t + 3)]);
      } else {
        if (((tag == 4) || (tag == 5))) {
          kput(H[(t + 1)]);
        } else {
          if ((tag == 7)) {
            if (((sp + 2) > R[16])) {
              die(1);
              return;
            }
            S[sp] = H[(t + 3)];
            S[(sp + 1)] = H[(t + 2)];
            sp = (sp + 2);
          }
        }
      }
    }
  }
}

void key_args(int args, int n, int s) {
  R[4] = 0;
  R[5] = 0;
  int i = 0;
  while ((i < n)) {
    key_term(H[(args + i)], s);
    i = (i + 1);
  }
  if ((R[5] > 1024)) {
    die(5);
  }
}

int key_eq(int k, int len) {
  if ((len != R[4])) {
    return 0;
  }
  int i = 0;
  while ((i < len)) {
    if ((H[(k + i)] != K[i])) {
      return 0;
    }
    i = (i + 1);
  }
  return 1;
}

int key_copy() {
  int k = alloc((R[4] + 1));
  int i = 0;
  while (((i < R[4]) && (R[1] == 0))) {
    H[(k + i)] = K[i];
    i = (i + 1);
  }
  return k;
}

int answer_eq(int e, int i) {
  int n = H[(e + 1)];
  int sp = 0;
  int j = 0;
  int kk = (n - 1);
  while ((kk >= 0)) {
    if (((sp + 1) > R[16])) {
      die(1);
      return 0;
    }
    S[sp] = H[((H[(e + 4)] + (i * n)) + kk)];
    sp = (sp + 1);
    kk = (kk - 1);
  }
  while (((sp > 0) && (R[1] == 0))) {
    sp = (sp - 1);
    int t = S[sp];
    int tag = H[t];
    if ((j >= R[4])) {
      return 0;
    }
    if ((K[j] != tag)) {
      return 0;
    }
    j = (j + 1);
    if ((tag == 1)) {
      if ((j >= R[4])) {
        return 0;
      }
      if ((K[j] != (H[(t + 1)] & 2147483647))) {
        return 0;
      }
      j = (j + 1);
    } else {
      if (((tag == 2) || (tag == 3))) {
        if ((j >= R[4])) {
          return 0;
        }
        if ((K[j] != H[(t + 2)])) {
          return 0;
        }
        j = (j + 1);
        if ((j >= R[4])) {
          return 0;
        }
        if ((K[j] != H[(t + 3)])) {
          return 0;
        }
        j = (j + 1);
      } else {
        if (((tag == 4) || (tag == 5))) {
          if ((j >= R[4])) {
            return 0;
          }
          if ((K[j] != H[(t + 1)])) {
            return 0;
          }
          j = (j + 1);
        } else {
          if ((tag == 7)) {
            if (((sp + 2) > R[16])) {
              die(1);
              return 0;
            }
            S[sp] = H[(t + 3)];
            S[(sp + 1)] = H[(t + 2)];
            sp = (sp + 2);
          }
        }
      }
    }
  }
  return ((j == R[4]) ? 1 : 0);
}

int copy_term(int t0, int s, int st, int store) {
  int sp = 1;
  S[0] = 8;
  S[1] = t0;
  while (((sp > 0) && (R[1] == 0))) {
    sp = (sp - 1);
    int hole = S[(2 * sp)];
    int t = walk(S[((2 * sp) + 1)], s);
    int r = t;
    if ((H[t] == 1)) {
      int i = 0;
      int found = 0;
      while (((i < R[6]) && (found == 0))) {
        if ((MP[(2 * i)] == t)) {
          r = MP[((2 * i) + 1)];
          found = 1;
        }
        i = (i + 1);
      }
      if ((found == 0)) {
        if ((((2 * R[6]) + 2) > R[20])) {
          die(1);
          return 16;
        }
        int nv = mk(1);
        if ((store != 0)) {
          H[(nv + 1)] = int((uint(R[6]) | 2147483648u));
        } else {
          H[(nv + 1)] = H[(st + 1)];
          H[(st + 1)] = (H[(st + 1)] + 1);
        }
        MP[(2 * R[6])] = t;
        MP[((2 * R[6]) + 1)] = nv;
        R[6] = (R[6] + 1);
        r = nv;
      }
    } else {
      if (((H[t] == 7) && (ground(t, ((2 * sp) + 4)) == 1))) {

      } else {
        if ((H[t] == 7)) {
          if ((((2 * sp) + 4) > R[16])) {
            die(1);
            return 16;
          }
          int pp = mk(7);
          r = pp;
          S[(2 * sp)] = (pp + 3);
          S[((2 * sp) + 1)] = H[(t + 3)];
          S[((2 * sp) + 2)] = (pp + 2);
          S[((2 * sp) + 3)] = H[(t + 2)];
          sp = (sp + 2);
        }
      }
    }
    H[hole] = r;
  }
  return H[8];
}

int qword(int rel, int j) {
  if ((j == 0)) {
    return rel;
  }
  if ((j == 1)) {
    return R[4];
  }
  return K[(j - 2)];
}

int eword(int e, int j) {
  if ((j == 0)) {
    return H[e];
  }
  if ((j == 1)) {
    return H[(e + 3)];
  }
  return H[((H[(e + 2)] + j) - 2)];
}

int trie_get(int t, int w) {
  int a = H[(t + 1)];
  int l = 0;
  while (((l < 7) && (a != 0))) {
    int ix = int(((uint(w) >> uint((5 * l))) & 31u));
    int bm = H[a];
    if ((((uint(bm) >> uint(ix)) & 1u) == 0u)) {
      return 0;
    }
    a = H[((a + 1) + int(countbits((uint(bm) & ((1u << uint(ix)) - 1u)))))];
    l = (l + 1);
  }
  return a;
}

int trie_slot(int t, int w) {
  int slot = (t + 1);
  int l = 0;
  while (((l < 7) && (R[1] == 0))) {
    int a = H[slot];
    int ix = int(((uint(w) >> uint((5 * l))) & 31u));
    int bm = ((a == 0) ? 0 : H[a]);
    int pos = int(countbits((uint(bm) & ((1u << uint(ix)) - 1u))));
    if (((a != 0) && (((uint(bm) >> uint(ix)) & 1u) != 0u))) {
      slot = ((a + 1) + pos);
    } else {
      int n = int(countbits(uint(bm)));
      int na = alloc((n + 2));
      H[na] = int((uint(bm) | (1u << uint(ix))));
      int i = 0;
      while (((i < pos) && (R[1] == 0))) {
        H[((na + 1) + i)] = H[((a + 1) + i)];
        i = (i + 1);
      }
      H[((na + 1) + pos)] = 0;
      while (((i < n) && (R[1] == 0))) {
        H[((na + 2) + i)] = H[((a + 1) + i)];
        i = (i + 1);
      }
      H[slot] = na;
      slot = ((na + 1) + pos);
    }
    l = (l + 1);
  }
  return slot;
}

int trie_node() {
  int t = alloc(2);
  H[t] = 0;
  H[(t + 1)] = 0;
  return t;
}

int key_node(int rel) {
  if ((R[35] == 0)) {
    return 0;
  }
  int t = R[35];
  int j = 0;
  while (((t > 0) && (j < (R[4] + 2)))) {
    t = trie_get(t, qword(rel, j));
    j = (j + 1);
  }
  if (((t > 0) || (t == 0))) {
    return 0;
  }
  int e = (0 - t);
  if (((H[e] == rel) && (key_eq(H[(e + 2)], H[(e + 3)]) == 1))) {
    return e;
  } else {
    return 0;
  }
}

void key_put(int rel, int e) {
  if ((R[35] == 0)) {
    R[35] = trie_node();
  }
  int t = R[35];
  int j = 0;
  int go = 1;
  while (((go == 1) && (R[1] == 0))) {
    int slot = trie_slot(t, qword(rel, j));
    int ch = H[slot];
    if ((ch == 0)) {
      H[slot] = (0 - e);
      go = 0;
    } else {
      if ((ch > 0)) {
        t = ch;
        j = (j + 1);
      } else {
        int f = (0 - ch);
        j = (j + 1);
        int nt = trie_node();
        H[slot] = nt;
        t = nt;
        while (((go == 1) && (R[1] == 0))) {
          int wq = qword(rel, j);
          int wf = eword(f, j);
          if ((wq == wf)) {
            int s2 = trie_slot(t, wq);
            int n2 = trie_node();
            H[s2] = n2;
            t = n2;
            j = (j + 1);
          } else {
            int s1 = trie_slot(t, wf);
            H[s1] = (0 - f);
            int s3 = trie_slot(t, wq);
            H[s3] = (0 - e);
            go = 0;
          }
        }
      }
    }
  }
  return;
}

int table_find(int rel, int args, int n, int s) {
  key_args(args, n, s);
  if ((R[3] == 0)) {
    R[35] = 0;
  }
  return key_node(rel);
}

int wait1(int e, int seen, int f) {
  int w = sn(7);
  int arr = alloc(1);
  H[(w + 8)] = arr;
  H[(w + 9)] = 1;
  int x = alloc(3);
  H[x] = e;
  H[(x + 1)] = seen;
  H[(x + 2)] = f;
  H[arr] = x;
  return w;
}

int wait_resume(int w) {
  int nw = H[(w + 9)];
  int arr = H[(w + 8)];
  int i = 0;
  while ((i < nw)) {
    int x = H[(arr + i)];
    if ((H[(H[x] + 7)] != H[(x + 1)])) {
      if ((nw == 1)) {
        return H[(x + 2)];
      }
      int rest = sn(7);
      int ra = alloc(nw);
      H[(rest + 8)] = ra;
      int cnt = 0;
      int j = 0;
      while (((j < nw) && (R[1] == 0))) {
        if ((j != i)) {
          H[(ra + cnt)] = H[(arr + j)];
          cnt = (cnt + 1);
        }
        j = (j + 1);
      }
      H[(rest + 9)] = cnt;
      return mplus(H[(x + 2)], rest);
    }
    i = (i + 1);
  }
  return 0;
}

int wait_merge(int a, int b) {
  int w = sn(7);
  int na = H[(a + 9)];
  int nb = H[(b + 9)];
  int arr = alloc((na + nb));
  H[(w + 8)] = arr;
  H[(w + 9)] = (na + nb);
  int i = 0;
  while (((i < na) && (R[1] == 0))) {
    H[(arr + i)] = H[(H[(a + 8)] + i)];
    i = (i + 1);
  }
  i = 0;
  while (((i < nb) && (R[1] == 0))) {
    H[((arr + na) + i)] = H[(H[(b + 8)] + i)];
    i = (i + 1);
  }
  return w;
}

int wait_map(int w, int kind, int goal, int frame, int entry) {
  int r = sn(7);
  int nw = H[(w + 9)];
  int arr = alloc(nw);
  H[(r + 8)] = arr;
  H[(r + 9)] = nw;
  int i = 0;
  while (((i < nw) && (R[1] == 0))) {
    int x = alloc(3);
    cp(x, H[(H[(w + 8)] + i)], 3);
    int f = sn(kind);
    H[(f + 2)] = H[(x + 2)];
    if ((kind == 5)) {
      H[(f + 1)] = goal;
      H[(f + 3)] = frame;
    } else {
      H[(f + 4)] = goal;
      H[(f + 5)] = frame;
      H[(f + 6)] = entry;
    }
    H[(x + 2)] = f;
    H[(arr + i)] = x;
    i = (i + 1);
  }
  return r;
}

int arith(int aop, int x, int y) {
  int tx = H[x];
  int ty = H[y];
  int r = 0;
  if ((((tx == 4) && (ty == 4)) && ((aop == 8) || ((aop == 9) || (aop == 10))))) {
    r = mk(4);
    int p = H[(x + 1)];
    int q = H[(y + 1)];
    if ((aop == 8)) {
      H[(r + 1)] = (((p != 0) && (q != 0)) ? 1 : 0);
    } else {
      if ((aop == 9)) {
        H[(r + 1)] = (((p != 0) || (q != 0)) ? 1 : 0);
      } else {
        H[(r + 1)] = (((p != 0) != (q != 0)) ? 1 : 0);
      }
    }
  }
  if (((tx == 3) && (aop > 7))) {
    return 0;
  }
  if ((((tx == 2) || (tx == 3)) && (tx == ty))) {
    if (((aop == 4) || (aop == 5))) {
      r = mk(4);
      if ((tx == 2)) {
        int64_t a = ld64((x + 2));
        int64_t b = ld64((y + 2));
        H[(r + 1)] = ((aop == 4) ? ((a < b) ? 1 : 0) : ((a <= b) ? 1 : 0));
      } else {
        double a = ldf((x + 2));
        double b = ldf((y + 2));
        H[(r + 1)] = ((aop == 4) ? ((a < b) ? 1 : 0) : ((a <= b) ? 1 : 0));
      }
    } else {
      if ((tx == 2)) {
        r = mk(2);
        int a = H[(x + 2)];
        int b = H[(y + 2)];
        int q = 0;
        if ((aop == 1)) {
          q = int((uint(a) + uint(b)));
        } else {
          if ((aop == 2)) {
            q = int((uint(a) - uint(b)));
          } else {
            if ((aop == 3)) {
              q = int((uint(a) * uint(b)));
            } else {
              if ((aop == 8)) {
                q = int((uint(a) & uint(b)));
              } else {
                if ((aop == 9)) {
                  q = int((uint(a) | uint(b)));
                } else {
                  if ((aop == 10)) {
                    q = int((uint(a) ^ uint(b)));
                  } else {
                    if ((aop == 11)) {
                      q = int((uint(a) << (uint(b) & 31u)));
                    } else {
                      if ((aop == 12)) {
                        q = (a >> int((uint(b) & 31u)));
                      } else {
                        if ((b == 0)) {

                        } else {
                          if (((a == (-2147483647 - 1)) && (b == (-1)))) {
                            if ((aop == 6)) {
                              q = a;
                            }
                          } else {
                            if ((aop == 6)) {
                              q = (a / b);
                            } else {
                              q = (a % b);
                            }
                          }
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }
        H[(r + 2)] = q;
        H[(r + 3)] = ((q < 0) ? (-1) : 0);
      } else {
        if (((aop == 6) || (aop == 7))) {

        } else {
          r = mk(3);
          double a = ldf((x + 2));
          double b = ldf((y + 2));
          double q = (a * b);
          if ((aop == 1)) {
            q = (a + b);
          }
          if ((aop == 2)) {
            q = (a - b);
          }
          stf((r + 2), q);
        }
      }
    }
  }
  return r;
}

int eval(int pc0, int frame, int st) {
  int sp = 0;
  int pc = pc0;
  int mode = 0;
  int res = 24;
  while ((R[1] == 0)) {
    if ((mode == 0)) {
      if ((R[2] == 0)) {
        die(2);
        return 24;
      }
      R[2] = (R[2] - 1);
      int op = W[pc];
      pc = (pc + 1);
      mode = 1;
      res = 24;
      if ((op == 1)) {
        res = unit(st);
      } else {
        if ((op == 2)) {

        } else {
          if (((op == 3) || (op == 4))) {
            int x = inst(pc, frame);
            int y = inst(pc, frame);
            int sub = H[st];
            int ok = unify(x, y, sub);
            if ((op == 3)) {
              if ((ok == 1)) {
                res = unit(with_sub(st, sub));
              } else {
                res = 24;
              }
            } else {
              if ((ok == 1)) {
                res = 24;
              } else {
                res = unit(st);
              }
            }
          } else {
            if (((op == 5) || (op == 6))) {
              if (((sp + 2) > R[18])) {
                die(1);
                return 24;
              }
              EV[sp] = op;
              EV[(sp + 1)] = ((pc + 1) + W[pc]);
              sp = (sp + 2);
              pc = (pc + 1);
              mode = 0;
            } else {
              if ((op == 7)) {
                int r = W[pc];
                int n = W[(pc + 1)];
                pc = (pc + 2);
                int a = alloc((n + 1));
                int i = 0;
                while (((i < n) && (R[1] == 0))) {
                  int tt = inst(pc, frame);
                  H[(a + i)] = tt;
                  i = (i + 1);
                }
                int q = sn(6);
                H[(q + 4)] = r;
                H[(q + 5)] = a;
                H[(q + 1)] = st;
                res = imm(q);
              } else {
                if ((op == 8)) {
                  int aop = W[pc];
                  pc = (pc + 1);
                  int x = walk(inst(pc, frame), H[st]);
                  int y = walk(inst(pc, frame), H[st]);
                  int z = inst(pc, frame);
                  int r = arith(aop, x, y);
                  if ((r != 0)) {
                    int sub = H[st];
                    int ok = unify(z, r, sub);
                    if ((ok == 1)) {
                      res = unit(with_sub(st, sub));
                    } else {
                      res = 24;
                    }
                  }
                } else {
                  if ((op == 9)) {
                    int l = alloc(4);
                    H[l] = W[pc];
                    H[(l + 1)] = W[(pc + 1)];
                    pc = (pc + 2);
                    int n = H[(l + 1)];
                    int terms = alloc((n + 1));
                    H[(l + 2)] = terms;
                    int i = 0;
                    while (((i < n) && (R[1] == 0))) {
                      int tt = inst(pc, frame);
                      H[(terms + i)] = tt;
                      i = (i + 1);
                    }
                    H[(l + 3)] = H[(st + 3)];
                    int ns = dup_state(st);
                    H[(ns + 3)] = l;
                    res = unit(ns);
                  } else {
                    if ((op == 10)) {
                      int bb = alloc(3);
                      H[bb] = W[pc];
                      pc = (pc + 1);
                      int tt = inst(pc, frame);
                      H[(bb + 1)] = walk(tt, H[st]);
                      H[(bb + 2)] = H[(st + 2)];
                      int ns = dup_state(st);
                      H[(ns + 2)] = bb;
                      res = unit(ns);
                    } else {
                      if ((op == 11)) {
                        int i = W[pc];
                        pc = (pc + 1);
                        int tt = inst(pc, frame);
                        int bb = H[(st + 2)];
                        while (((bb != 0) && (H[bb] != i))) {
                          bb = H[(bb + 2)];
                        }
                        int x = 16;
                        if ((bb != 0)) {
                          x = H[(bb + 1)];
                        }
                        int sub = H[st];
                        int ok = unify(tt, x, sub);
                        if ((ok == 1)) {
                          res = unit(with_sub(st, sub));
                        } else {
                          res = 24;
                        }
                      } else {
                        die(3);
                        return 24;
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    } else {
      if ((sp == 0)) {
        return res;
      }
      sp = (sp - 2);
      int fk = EV[sp];
      int fv = EV[(sp + 1)];
      if ((fk == 5)) {
        res = bind(res, fv, frame);
      } else {
        if ((fk == 6)) {
          EV[sp] = 7;
          EV[(sp + 1)] = res;
          sp = (sp + 2);
          pc = fv;
          mode = 0;
        } else {
          res = mplus(fv, res);
        }
      }
    }
  }
  return 24;
}

int whnf(int s0) {
  int sp = 0;
  int cur = s0;
  int mode = 0;
  int res = 24;
  while ((R[1] == 0)) {
    if ((mode == 0)) {
      if ((R[2] == 0)) {
        die(2);
        return 24;
      }
      R[2] = (R[2] - 1);
      int k = H[cur];
      if ((((k == 1) || (k == 2)) || ((k == 3) || (k == 7)))) {
        res = cur;
        mode = 1;
      } else {
        if ((((k == 4) || (k == 5)) || (k == 9))) {
          if (((sp + 3) > R[17])) {
            die(1);
            return 24;
          }
          C[sp] = k;
          C[(sp + 1)] = cur;
          C[(sp + 2)] = 0;
          sp = (sp + 3);
          cur = H[(cur + 2)];
        } else {
          if ((k == 8)) {
            int e = H[(cur + 6)];
            int n = H[(e + 1)];
            int found = 0;
            if ((H[(cur + 3)] < 0)) {
              H[(cur + 3)] = H[(e + 7)];
            }
            while ((((found == 0) && (H[(cur + 7)] < H[(cur + 3)])) && (R[1] == 0))) {
              int i = H[(cur + 7)];
              H[(cur + 7)] = (i + 1);
              int st = dup_state(H[(cur + 1)]);
              R[6] = 0;
              int sub = H[st];
              int ok = 1;
              int kk = 0;
              while (((kk < n) && (ok == 1))) {
                int ct = copy_term(H[((H[(e + 4)] + (i * n)) + kk)], 0, st, 0);
                ok = unify(H[(H[(cur + 5)] + kk)], ct, sub);
                kk = (kk + 1);
              }
              if ((ok == 1)) {
                H[st] = sub;
                int nx = clone(cur);
                int cs = sn(2);
                H[(cs + 1)] = st;
                H[(cs + 2)] = nx;
                res = cs;
                mode = 1;
                found = 1;
              }
            }
            if ((found == 0)) {
              int nx = clone(cur);
              H[(nx + 3)] = (-1);
              res = wait1(e, H[(cur + 3)], nx);
              mode = 1;
            }
          } else {
            if ((k == 6)) {
              int rel = H[(cur + 4)];
              int base = (5 + (3 * rel));
              int w0 = W[base];
              int np = (w0 & 2147483647);
              int ns = W[(base + 1)];
              int body = W[(base + 2)];
              int args = H[(cur + 5)];
              int cst = H[(cur + 1)];
              if ((w0 < 0)) {
                int e = table_find(rel, args, np, H[cst]);
                if ((e != 0)) {
                  int r = sn(8);
                  H[(r + 6)] = e;
                  H[(r + 7)] = 0;
                  H[(r + 5)] = args;
                  H[(r + 1)] = cst;
                  H[(r + 3)] = (-1);
                  cur = r;
                } else {
                  int e2 = alloc(10);
                  H[e2] = rel;
                  H[(e2 + 1)] = np;
                  int kk = key_copy();
                  H[(e2 + 2)] = kk;
                  H[(e2 + 3)] = R[4];
                  H[(e2 + 4)] = 0;
                  H[(e2 + 5)] = 0;
                  H[(e2 + 6)] = 0;
                  H[(e2 + 7)] = 0;
                  H[(e2 + 8)] = 0;
                  H[(e2 + 9)] = R[3];
                  R[3] = e2;
                  key_put(rel, e2);
                  int f = alloc((ns + 1));
                  int st = dup_state(cst);
                  int i = 0;
                  while (((i < ns) && (R[1] == 0))) {
                    if ((i < np)) {
                      H[(f + i)] = H[(args + i)];
                    } else {
                      int tv = mk(1);
                      H[(tv + 1)] = H[(st + 1)];
                      H[(st + 1)] = (H[(st + 1)] + 1);
                      H[(f + i)] = tv;
                    }
                    i = (i + 1);
                  }
                  int m = sn(9);
                  int ct = eval(body, f, st);
                  H[(m + 2)] = ct;
                  H[(m + 6)] = e2;
                  H[(m + 5)] = args;
                  cur = m;
                }
              } else {
                int f = alloc((ns + 1));
                int st = dup_state(cst);
                int i = 0;
                while (((i < ns) && (R[1] == 0))) {
                  if ((i < np)) {
                    H[(f + i)] = H[(args + i)];
                  } else {
                    int tv = mk(1);
                    H[(tv + 1)] = H[(st + 1)];
                    H[(st + 1)] = (H[(st + 1)] + 1);
                    H[(f + i)] = tv;
                  }
                  i = (i + 1);
                }
                cur = eval(body, f, st);
              }
            } else {
              die(4);
              return 24;
            }
          }
        }
      }
    } else {
      if ((sp == 0)) {
        return res;
      }
      sp = (sp - 3);
      int fk = C[sp];
      int node = C[(sp + 1)];
      int saved = C[(sp + 2)];
      int a = res;
      int ak = H[a];
      if ((fk == 4)) {
        if ((ak == 1)) {
          cur = H[(node + 3)];
          mode = 0;
        } else {
          if ((ak == 7)) {
            int r = wait_resume(a);
            if ((r != 0)) {
              res = imm(mplus(H[(node + 3)], r));
            } else {
              if (((sp + 3) > R[17])) {
                die(1);
                return 24;
              }
              C[sp] = 20;
              C[(sp + 1)] = node;
              C[(sp + 2)] = a;
              sp = (sp + 3);
              cur = H[(node + 3)];
              mode = 0;
            }
          } else {
            if ((ak == 3)) {
              int x = H[(a + 2)];
              int b = H[(node + 3)];
              if (((R[14] & 1) == 0)) {
                H[(node + 2)] = b;
                H[(node + 3)] = x;
              } else {
                H[(node + 2)] = x;
                H[(node + 3)] = b;
              }
              H[(a + 2)] = node;
              res = a;
            } else {
              H[(node + 2)] = H[(a + 2)];
              H[(a + 2)] = node;
              res = a;
            }
          }
        }
      } else {
        if ((fk == 20)) {
          if ((ak == 7)) {
            res = wait_merge(a, saved);
          } else {
            if ((ak == 1)) {
              res = saved;
            } else {
              if ((ak == 3)) {
                H[(node + 2)] = saved;
                H[(node + 3)] = H[(a + 2)];
                H[(a + 2)] = node;
                res = a;
              } else {
                H[(node + 2)] = H[(a + 2)];
                H[(node + 3)] = saved;
                H[(a + 2)] = node;
                res = a;
              }
            }
          }
        } else {
          if ((fk == 5)) {
            int g = H[(node + 1)];
            int f = H[(node + 3)];
            if ((ak == 1)) {
              res = 24;
            } else {
              if ((ak == 3)) {
                H[(node + 2)] = H[(a + 2)];
                H[(a + 2)] = node;
                res = a;
              } else {
                if ((ak == 7)) {
                  int r = wait_resume(a);
                  if ((r != 0)) {
                    res = imm(bind(r, g, f));
                  } else {
                    res = wait_map(a, 5, g, f, 0);
                  }
                } else {
                  int e = eval(g, f, H[(a + 1)]);
                  H[(node + 2)] = H[(a + 2)];
                  int i = 0;
                  while ((i < 4)) {
                    H[(a + i)] = 0;
                    i = (i + 1);
                  }
                  H[a] = 4;
                  H[(a + 2)] = e;
                  H[(a + 3)] = node;
                  cur = a;
                  mode = 0;
                }
              }
            }
          } else {
            if ((ak == 1)) {
              res = 24;
            } else {
              if ((ak == 3)) {
                int m = clone(node);
                H[(m + 2)] = H[(a + 2)];
                res = imm(m);
              } else {
                if ((ak == 7)) {
                  int r = wait_resume(a);
                  if ((r != 0)) {
                    int m = clone(node);
                    H[(m + 2)] = r;
                    res = imm(m);
                  } else {
                    res = wait_map(a, 9, 0, H[(node + 5)], H[(node + 6)]);
                  }
                } else {
                  int rest = clone(node);
                  H[(rest + 2)] = H[(a + 2)];
                  int e = H[(node + 6)];
                  int n = H[(e + 1)];
                  int ast = H[(a + 1)];
                  int asub = H[ast];
                  key_args(H[(node + 5)], n, asub);
                  int cached = 0;
                  int i = 0;
                  while (((i < H[(e + 7)]) && (cached == 0))) {
                    if (((R[14] & 16) == 0)) {
                      cached = answer_eq(e, i);
                    }
                    i = (i + 1);
                  }
                  if ((cached == 1)) {
                    cur = rest;
                    mode = 0;
                  } else {
                    if ((H[(e + 7)] == H[(e + 8)])) {
                      int cap = ((H[(e + 8)] != 0) ? (H[(e + 8)] * 2) : 8);
                      int nn = ((n != 0) ? n : 1);
                      int na = alloc((cap * nn));
                      i = 0;
                      while (((i < (H[(e + 7)] * n)) && (R[1] == 0))) {
                        H[(na + i)] = H[(H[(e + 4)] + i)];
                        i = (i + 1);
                      }
                      H[(e + 4)] = na;
                      H[(e + 8)] = cap;
                    }
                    R[6] = 0;
                    i = 0;
                    while (((i < n) && (R[1] == 0))) {
                      int ct = copy_term(H[(H[(node + 5)] + i)], asub, ast, 1);
                      H[((H[(e + 4)] + (H[(e + 7)] * n)) + i)] = ct;
                      i = (i + 1);
                    }
                    H[(e + 7)] = (H[(e + 7)] + 1);
                    int cs = sn(2);
                    H[(cs + 1)] = ast;
                    H[(cs + 2)] = rest;
                    res = cs;
                  }
                }
              }
            }
          }
        }
      }
    }
  }
  return 24;
}

int push(int pc, int fr, int next) {
  int n = alloc(3);
  H[n] = pc;
  H[(n + 1)] = fr;
  H[(n + 2)] = next;
  return n;
}

int viable(int pc0, int fr) {
  int h0 = R[0];
  int s0 = 0;
  int sp = 1;
  RS[0] = pc0;
  int any = 0;
  int pb = (R[23] >> 1);
  while ((((sp > 0) && (any == 0)) && (R[1] == 0))) {
    sp = (sp - 1);
    int pc = RS[sp];
    int tm = R[29];
    int np = 0;
    int go = 1;
    while ((((go == 1) && (any == 0)) && (R[1] == 0))) {
      int op = W[pc];
      if ((op == 5)) {
        if ((((pb + np) + 1) > R[23])) {
          any = 1;
        } else {
          RS[(pb + np)] = ((pc + 2) + W[(pc + 1)]);
          np = (np + 1);
          pc = (pc + 2);
        }
      } else {
        if (((op == 6) && (np == 0))) {
          if (((sp + 2) > pb)) {
            any = 1;
          } else {
            RS[sp] = (pc + 2);
            RS[(sp + 1)] = ((pc + 2) + W[(pc + 1)]);
            sp = (sp + 2);
          }
          go = 0;
        } else {
          if ((op == 2)) {
            go = 0;
          } else {
            if (((op == 3) || (op == 4))) {
              int q = (pc + 1);
              int x = inst(q, fr);
              int y = inst(q, fr);
              int t1 = R[29];
              int ok = unify(x, y, s0);
              if ((op == 4)) {
                while ((R[29] > t1)) {
                  R[29] = (R[29] - 1);
                  B[TR[R[29]]] = 0;
                }
              }
              int pass = (((op == 3) == (ok == 1)) ? 1 : 0);
              if ((pass == 0)) {
                go = 0;
              } else {
                if ((np == 0)) {
                  any = 1;
                } else {
                  np = (np - 1);
                  pc = RS[(pb + np)];
                }
              }
            } else {
              any = 1;
            }
          }
        }
      }
    }
    while ((R[29] > tm)) {
      R[29] = (R[29] - 1);
      B[TR[R[29]]] = 0;
    }
  }
  R[0] = h0;
  return any;
}

int gc_term(int t0, int delta) {
  int sp = 1;
  S[0] = 8;
  S[1] = t0;
  while (((sp > 0) && (R[1] == 0))) {
    sp = (sp - 1);
    int hole = S[(2 * sp)];
    int t = S[((2 * sp) + 1)];
    int r = t;
    int go = 1;
    while ((go == 1)) {
      go = 0;
      if ((((H[t] == 1) && (t >= R[36])) && ((R[14] & 4) == 0))) {
        int id = H[(t + 1)];
        if (((id >= 0) && (id < R[22]))) {
          int b = B[id];
          if ((b > 0)) {
            t = b;
            go = 1;
          }
        }
      }
    }
    if ((t < R[36])) {
      r = t;
    } else {
      if ((H[t] == 15)) {
        r = H[(t + 1)];
      } else {
        if ((H[t] == 1)) {
          int id = H[(t + 1)];
          if ((((id >= 0) && (id < R[22])) && (B[id] < 0))) {
            r = ((0 - B[id]) - 1);
          } else {
            int n = alloc(4);
            cp(n, t, 4);
            r = (n - delta);
            if (((id >= 0) && (id < R[22]))) {
              H[(n + 1)] = R[39];
              R[39] = (R[39] + 1);
              B[id] = ((0 - r) - 1);
            }
          }
        } else {
          if ((H[t] == 7)) {
            if ((((2 * sp) + 4) > R[16])) {
              die(1);
              return 16;
            }
            int n = alloc(4);
            H[n] = 7;
            H[(n + 1)] = H[(t + 1)];
            r = (n - delta);
            S[(2 * sp)] = (n + 3);
            S[((2 * sp) + 1)] = H[(t + 3)];
            S[((2 * sp) + 2)] = (n + 2);
            S[((2 * sp) + 3)] = H[(t + 2)];
            sp = (sp + 2);
            H[t] = 15;
            H[(t + 1)] = r;
          } else {
            int n = alloc(4);
            cp(n, t, 4);
            r = (n - delta);
            H[t] = 15;
            H[(t + 1)] = r;
          }
        }
      }
    }
    H[hole] = r;
  }
  return H[8];
}

int gc_frame(int f, int delta) {
  if ((f < R[36])) {
    return f;
  }
  int h = H[(f - 1)];
  if ((h < 0)) {
    return ((0 - h) - 1);
  }
  int n0 = alloc((h + 1));
  H[n0] = h;
  int nf = (n0 + 1);
  int fin = (nf - delta);
  H[(f - 1)] = ((0 - fin) - 1);
  int i = 0;
  while (((i < h) && (R[1] == 0))) {
    int ct = gc_term(H[(f + i)], delta);
    H[(nf + i)] = ct;
    i = (i + 1);
  }
  return fin;
}

int gc_goals(int g0, int delta) {
  int g = g0;
  int prev = 0;
  int head = 0;
  while (((g != 0) && (R[1] == 0))) {
    int n = alloc(3);
    H[n] = H[g];
    H[(n + 2)] = 0;
    int fr = gc_frame(H[(g + 1)], delta);
    H[(n + 1)] = fr;
    if ((prev != 0)) {
      H[(prev + 2)] = (n - delta);
    } else {
      head = (n - delta);
    }
    prev = n;
    g = H[(g + 2)];
  }
  return head;
}

int gc_log(int g0, int delta) {
  int g = g0;
  int prev = 0;
  int head = 0;
  while (((g != 0) && (R[1] == 0))) {
    int k = H[(g + 1)];
    int n = alloc(4);
    H[n] = H[g];
    H[(n + 1)] = k;
    H[(n + 3)] = 0;
    int ts = alloc((k + 1));
    H[(n + 2)] = (ts - delta);
    int i = 0;
    while (((i < k) && (R[1] == 0))) {
      int ct = gc_term(H[(H[(g + 2)] + i)], delta);
      H[(ts + i)] = ct;
      i = (i + 1);
    }
    if ((prev != 0)) {
      H[(prev + 3)] = (n - delta);
    } else {
      head = (n - delta);
    }
    prev = n;
    g = H[(g + 3)];
  }
  return head;
}

int gc_vars(int g0, int delta) {
  int g = g0;
  int prev = 0;
  int head = 0;
  while (((g != 0) && (R[1] == 0))) {
    int seen = 0;
    int s = ((head == 0) ? 0 : (head + delta));
    while (((s != 0) && (seen == 0))) {
      if ((H[s] == H[g])) {
        seen = 1;
      }
      s = ((H[(s + 2)] == 0) ? 0 : (H[(s + 2)] + delta));
    }
    if ((seen == 0)) {
      int n = alloc(3);
      H[n] = H[g];
      H[(n + 2)] = 0;
      int ct = gc_term(H[(g + 1)], delta);
      H[(n + 1)] = ct;
      if ((prev != 0)) {
        H[(prev + 2)] = (n - delta);
      } else {
        head = (n - delta);
      }
      prev = n;
    }
    g = H[(g + 2)];
  }
  return head;
}

void gc() {
  int top0 = R[0];
  int delta = (top0 - R[36]);
  R[39] = 0;
  R[25] = gc_goals(R[25], delta);
  R[26] = gc_log(R[26], delta);
  R[27] = gc_vars(R[27], delta);
  int i = 0;
  while (((i < R[37]) && (i < R[22]))) {
    B[i] = 0;
    i = (i + 1);
  }
  R[37] = R[39];
  R[29] = 0;
  int size = (R[0] - top0);
  i = 0;
  while ((i < size)) {
    H[(R[36] + i)] = H[(top0 + i)];
    i = (i + 1);
  }
  R[0] = (R[36] + size);
  R[38] = (((2 * size) > 65536) ? (2 * size) : 65536);
  R[31] = (R[31] + 1);
}

int dfs(int resume) {
  int gs = R[25];
  int lg = R[26];
  int vars = R[27];
  int frame = 0;
  int go = 1;
  int pc = 0;
  int bt = resume;
  R[11] = 0;
  int s0 = 0;
  while (((go == 1) && (R[1] == 0))) {
    if ((bt == 1)) {
      bt = 0;
      if ((R[28] == 0)) {
        go = 0;
      } else {
        R[28] = (R[28] - 7);
        int k = R[28];
        while ((R[29] > CP[(k + 2)])) {
          R[29] = (R[29] - 1);
          B[TR[R[29]]] = 0;
        }
        R[0] = CP[(k + 3)];
        lg = CP[(k + 4)];
        vars = CP[(k + 5)];
        gs = push(CP[k], CP[(k + 6)], CP[(k + 1)]);
      }
    } else {
      if ((gs == 0)) {
        int st = alloc(4);
        H[st] = 0;
        H[(st + 1)] = 0;
        H[(st + 2)] = vars;
        H[(st + 3)] = lg;
        R[12] = st;
        R[11] = 1;
        go = 0;
      } else {
        if ((R[2] == 0)) {
          die(2);
          return 0;
        }
        R[2] = (R[2] - 1);
        pc = H[gs];
        frame = H[(gs + 1)];
        gs = H[(gs + 2)];
        int op = W[pc];
        pc = (pc + 1);
        if ((op == 1)) {

        } else {
          if ((op == 2)) {
            bt = 1;
          } else {
            if (((op == 3) || (op == 4))) {
              int x = inst(pc, frame);
              int y = inst(pc, frame);
              int tm = R[29];
              int ok = unify(x, y, s0);
              if ((op == 4)) {
                while ((R[29] > tm)) {
                  R[29] = (R[29] - 1);
                  B[TR[R[29]]] = 0;
                }
                if ((ok == 1)) {
                  bt = 1;
                }
              } else {
                if ((ok == 0)) {
                  bt = 1;
                }
              }
            } else {
              if ((op == 5)) {
                int g2 = ((pc + 1) + W[pc]);
                pc = (pc + 1);
                gs = push(pc, frame, push(g2, frame, gs));
              } else {
                if ((op == 6)) {
                  int g2 = ((pc + 1) + W[pc]);
                  pc = (pc + 1);
                  int va = viable(pc, frame);
                  int vb = viable(g2, frame);
                  if (((va == 0) && (vb == 0))) {
                    bt = 1;
                  } else {
                    if ((vb == 0)) {
                      gs = push(pc, frame, gs);
                    } else {
                      if ((va == 0)) {
                        gs = push(g2, frame, gs);
                      } else {
                        if (((R[28] + 7) > R[32])) {
                          die(1);
                          return 0;
                        }
                        CP[R[28]] = g2;
                        CP[(R[28] + 1)] = gs;
                        CP[(R[28] + 2)] = R[29];
                        CP[(R[28] + 3)] = R[0];
                        CP[(R[28] + 4)] = lg;
                        CP[(R[28] + 5)] = vars;
                        CP[(R[28] + 6)] = frame;
                        R[28] = (R[28] + 7);
                        gs = push(pc, frame, gs);
                      }
                    }
                  }
                } else {
                  if ((op == 7)) {
                    int rel = W[pc];
                    int n = W[(pc + 1)];
                    pc = (pc + 2);
                    int base = (5 + (3 * rel));
                    int w0 = W[base];
                    int ns = W[(base + 1)];
                    if (((w0 < 0) || (R[28] > 0))) {
                      R[11] = 2;
                      go = 0;
                    } else {
                      int f0 = alloc((ns + 1));
                      H[f0] = ns;
                      int f = (f0 + 1);
                      int i = 0;
                      while (((i < n) && (R[1] == 0))) {
                        int tt = inst(pc, frame);
                        H[(f + i)] = tt;
                        i = (i + 1);
                      }
                      while (((i < ns) && (R[1] == 0))) {
                        int tv = mk(1);
                        H[(tv + 1)] = R[37];
                        R[37] = (R[37] + 1);
                        H[(f + i)] = tv;
                        i = (i + 1);
                      }
                      gs = push(W[(base + 2)], f, gs);
                      if ((((((R[0] - R[36]) > R[38]) || ((2 * R[37]) > R[22])) || ((2 * R[29]) > R[33])) && ((R[14] & 8) == 0))) {
                        R[25] = gs;
                        R[26] = lg;
                        R[27] = vars;
                        gc();
                        gs = R[25];
                        lg = R[26];
                        vars = R[27];
                      }
                    }
                  } else {
                    if ((op == 8)) {
                      int aop = W[pc];
                      pc = (pc + 1);
                      int x = walk(inst(pc, frame), 0);
                      int y = walk(inst(pc, frame), 0);
                      int z = inst(pc, frame);
                      int r = arith(aop, x, y);
                      if ((r == 0)) {
                        bt = 1;
                      } else {
                        int ok = unify(z, r, s0);
                        if ((ok == 0)) {
                          bt = 1;
                        }
                      }
                    } else {
                      if ((op == 9)) {
                        int l = alloc(4);
                        H[l] = W[pc];
                        H[(l + 1)] = W[(pc + 1)];
                        pc = (pc + 2);
                        int n = H[(l + 1)];
                        int terms = alloc((n + 1));
                        H[(l + 2)] = terms;
                        int i = 0;
                        while (((i < n) && (R[1] == 0))) {
                          int tt = inst(pc, frame);
                          H[(terms + i)] = tt;
                          i = (i + 1);
                        }
                        H[(l + 3)] = lg;
                        lg = l;
                      } else {
                        if ((op == 10)) {
                          int bb = alloc(3);
                          H[bb] = W[pc];
                          pc = (pc + 1);
                          int tt = inst(pc, frame);
                          H[(bb + 1)] = walk(tt, 0);
                          H[(bb + 2)] = vars;
                          vars = bb;
                        } else {
                          if ((op == 11)) {
                            int i = W[pc];
                            pc = (pc + 1);
                            int tt = inst(pc, frame);
                            int bb = vars;
                            while (((bb != 0) && (H[bb] != i))) {
                              bb = H[(bb + 2)];
                            }
                            int x = 16;
                            if ((bb != 0)) {
                              x = H[(bb + 1)];
                            }
                            int ok = unify(tt, x, s0);
                            if ((ok == 0)) {
                              bt = 1;
                            }
                          } else {
                            die(3);
                            return 0;
                          }
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }
  if ((R[11] == 2)) {
    while ((R[29] > 0)) {
      R[29] = (R[29] - 1);
      B[TR[R[29]]] = 0;
    }
    R[28] = 0;
    R[24] = 0;
    R[0] = R[36];
  }
  R[25] = gs;
  R[26] = lg;
  R[27] = vars;
  return 0;
}

[shader("compute")] [numthreads(1, 1, 1)]
void main(uint3 tid : SV_DispatchThreadID) {
  int cmd = R[7];
  if ((cmd == 1)) {
    R[0] = R[8];
    R[1] = 0;
    R[2] = 200000000;
    R[24] = 0;
    R[3] = 0;
    R[4] = 0;
    R[5] = 0;
    R[6] = 0;
    int i = 0;
    while ((i < 64)) {
      H[i] = 0;
      i = (i + 1);
    }
    H[16] = 6;
    H[24] = 1;
    H[40] = 1;
    R[34] = alloc((W[3] + 1));
    i = 0;
    while (((i < W[3]) && (R[1] == 0))) {
      int kt = konst_new(i);
      H[(R[34] + i)] = kt;
      i = (i + 1);
    }
    int st = alloc(4);
    H[st] = 40;
    H[(st + 1)] = 0;
    H[(st + 2)] = 0;
    H[(st + 3)] = 0;
    R[12] = st;
  } else {
    if ((cmd == 5)) {
      reroot(R[8]);
    } else {
      if ((cmd == 6)) {
        R[24] = 1;
        R[28] = 0;
        R[29] = 0;
        R[26] = 0;
        R[27] = 0;
        R[36] = R[0];
        R[38] = 65536;
        R[31] = 0;
        int ns = W[(5 + 1)];
        int f0 = alloc((ns + 1));
        H[f0] = ns;
        int f = (f0 + 1);
        int i = 0;
        while (((i < ns) && (R[1] == 0))) {
          int tv = mk(1);
          H[(tv + 1)] = i;
          H[(f + i)] = tv;
          i = (i + 1);
        }
        R[37] = ns;
        R[25] = push(W[(5 + 2)], f, 0);
        dfs(0);
      } else {
        if ((cmd == 7)) {
          dfs(1);
        } else {
          if ((cmd == 2)) {
            int q = sn(6);
            H[(q + 4)] = R[8];
            H[(q + 5)] = R[9];
            H[(q + 1)] = R[10];
            R[13] = imm(q);
          } else {
            if ((cmd == 3)) {
              int s = R[13];
              R[11] = 0;
              int go = 1;
              while (((go == 1) && (R[1] == 0))) {
                s = whnf(s);
                int k = H[s];
                if ((k == 1)) {
                  go = 0;
                } else {
                  if ((k == 3)) {
                    s = H[(s + 2)];
                  } else {
                    if ((k == 7)) {
                      int r = wait_resume(s);
                      if ((r == 0)) {
                        go = 0;
                      } else {
                        s = r;
                      }
                    } else {
                      R[12] = H[(s + 1)];
                      R[13] = H[(s + 2)];
                      R[11] = 1;
                      go = 0;
                    }
                  }
                }
              }
            } else {
              int sub = R[10];
              R[11] = unify(R[8], R[9], sub);
              R[10] = sub;
            }
          }
        }
      }
    }
  }
}
