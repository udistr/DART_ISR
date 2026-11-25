"""Add one perturbation from the WRFDA perturbation bank to ./wrfvar_output.

usage: python add_bank_perts.py MEMBER PERTS_DIR [SEED]

The bank (PERTS_DIR/pert_bank_mem_<k>.nc, made by gen_pert_bank.csh) is
shuffled with SEED and member n takes the n-th entry, so all members of one
call set (same SEED, e.g. the analysis date) get DIFFERENT perturbations.
Drawing with replacement, as before, gave ~4 duplicated pairs among 30
members, which then stayed identical for the whole experiment.

Writes the bank member used to mem<MEMBER>_pert_bank_num.  Any error is
written to add_perts.err; the calling csh scripts treat a non-empty
add_perts.err as failure.
"""
import glob
import os
import re
import sys

import numpy as np
import netCDF4 as nc

# scaling of the bank perturbations (same values as the DART tutorial)
SCALE = {'U': 1.3, 'V': 1.3, 'T': 1.3, 'QVAPOR': 1.3, 'MU': 0.6}
# bank variable -> wrfinput variable it is added to.  WRF >= 4 reads potential
# temperature from THM (with use_theta_m=0 it is dry theta, like the bank's T).
TARGET = {'U': 'U', 'V': 'V', 'T': 'THM', 'QVAPOR': 'QVAPOR', 'MU': 'MU'}
WRF_FILE = 'wrfvar_output'


def bank_members(perts_dir):
    ids = []
    for f in glob.glob(os.path.join(perts_dir, 'pert_bank_mem_*.nc')):
        m = re.search(r'pert_bank_mem_(\d+)\.nc$', f)
        if m:
            ids.append(int(m.group(1)))
    return sorted(ids)


def add_perts(member, perts_dir, seed):
    ids = bank_members(perts_dir)
    if member > len(ids):
        raise RuntimeError('only %d bank members in %s, member %d needs at least %d'
                           % (len(ids), perts_dir, member, member))
    bank = int(np.random.default_rng(seed).permutation(ids)[member - 1])

    with open('mem%d_pert_bank_num' % member, 'w') as f:
        f.write(str(bank))
    print('member %d uses bank member %d' % (member, bank))

    with nc.Dataset(os.path.join(perts_dir, 'pert_bank_mem_%d.nc' % bank)) as pert, \
         nc.Dataset(WRF_FILE, 'r+') as wrf:
        for pvar, wvar in TARGET.items():
            wrf.variables[wvar][:] = wrf.variables[wvar][:] + SCALE[pvar] * pert.variables[pvar][:]
    print('perts added')


if __name__ == '__main__':
    import traceback
    err = open('add_perts.err', 'w')
    try:
        member = int(sys.argv[1]) if len(sys.argv) > 1 else 1
        perts_dir = sys.argv[2] if len(sys.argv) > 2 else '.'
        seed = int(sys.argv[3]) if len(sys.argv) > 3 else 0
        add_perts(member, perts_dir, seed)
    except Exception:
        # make sure the error ends up in add_perts.err (the scripts check it)
        traceback.print_exc(file=err)
        err.close()
        sys.exit(1)
    err.close()
