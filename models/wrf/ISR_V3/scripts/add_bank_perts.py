"""Add one perturbation from the WRFDA perturbation bank to ./wrfvar_output.

usage: python add_bank_perts.py MEMBER PERTS_DIR [SEED]

The bank (PERTS_DIR/pert_bank_mem_<k>.nc, made by gen_pert_bank.csh) is
shuffled with SEED and member n takes the n-th entry, so all members of one
call set (same SEED, e.g. the analysis date) get DIFFERENT perturbations.
Drawing with replacement, as before, gave ~4 duplicated pairs among 30
members, which then stayed identical for the whole experiment.

The bank holds U, V, T, QVAPOR and MU only.  After adding them, PH is
recomputed so that the perturbed state is hydrostatically consistent in
WRF's own equation of state (see rebalance_ph).  Without this, every 1 K of
theta perturbation raises the pressure WRF diagnoses by ~460 Pa (10 hPa rms
for this bank).  pert_wrf_bc puts this state into the lateral boundaries, and
in the specified/relaxation zone the imbalance is forced every time step:
all members developed spurious winds of 30-60 m/s next to the boundaries
within one 6-h cycle and one member blew up (ISR_V3 test, January 2020).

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

# constants as in WRF share/module_model_constants.F
R_D = 287.0
R_V = 461.6
CP = 7.0 * R_D / 2.0
CV = CP - R_D
P1000MB = 100000.0
T0 = 300.0


def bank_members(perts_dir):
    ids = []
    for f in glob.glob(os.path.join(perts_dir, 'pert_bank_mem_*.nc')):
        m = re.search(r'pert_bank_mem_(\d+)\.nc$', f)
        if m:
            ids.append(int(m.group(1)))
    return sorted(ids)


def global_int(wrf, name, default):
    return int(wrf.getncattr(name)) if name in wrf.ncattrs() else default


def rebalance_ph(wrf, mu_old, th_old, qv_old):
    """Recompute PH after MU, THM and QVAPOR were perturbed.

    WRF diagnoses pressure from the equation of state
        p = p1000 * (R_d * theta * qvf / (p1000 * alpha))**(cp/cv),
    with the inverse density alpha taken from the geopotential thickness of
    each layer (hypsometric_opt 1 or 2, as in calc_p_rho_phi).  For every
    layer the old pressure is diagnosed this way, the hydrostatic change
    implied by the perturbation is added (dry mass: C3H * dMU; water vapour
    load: the change of vapour mass above the level), and the thickness that
    gives this pressure with the new theta and vapour is integrated upward
    from the unchanged surface geopotential.  With a zero perturbation PH is
    returned unchanged.
    """
    v = wrf.variables
    hyps = global_int(wrf, 'HYPSOMETRIC_OPT', 2)
    theta_m = global_int(wrf, 'USE_THETA_M', 0)

    c1h, c2h, c3h, c4h, rdnw = (np.asarray(v[n][0], 'f8') for n in ('C1H', 'C2H', 'C3H', 'C4H', 'RDNW'))
    c3f, c4f = (np.asarray(v[n][0], 'f8') for n in ('C3F', 'C4F'))
    ptop = float(v['P_TOP'][0])
    mub = np.asarray(v['MUB'][0], 'f8')
    mut_old = mu_old + mub
    mut_new = np.asarray(v['MU'][0], 'f8') + mub
    nz = c1h.size

    def thickness(k, mut):
        """dry-pressure measure of layer k: alpha = (phi(k+1) - phi(k)) / thickness"""
        if hyps == 2:
            pfd = c3f[k] * mut + c4f[k] + ptop
            pfu = c3f[k + 1] * mut + c4f[k + 1] + ptop
            phm = c3h[k] * mut + c4h[k] + ptop
            return phm * np.log(pfd / pfu)
        return -(c1h[k] * mut + c2h[k]) / rdnw[k]

    qv_new = np.asarray(v['QVAPOR'][0], 'f8')

    # change of the water vapour load at the half levels, from the top down
    dload = np.zeros_like(qv_new)
    above = np.zeros_like(mut_new)
    for k in range(nz - 1, -1, -1):
        dp_dry = (c3f[k] - c3f[k + 1]) * mut_new + (c4f[k] - c4f[k + 1])
        dq = (qv_new[k] - qv_old[k]) * dp_dry
        dload[k] = above + 0.5 * dq
        above = above + dq

    phb = np.asarray(v['PHB'][0], 'f8')
    phi_old = np.asarray(v['PH'][0], 'f8') + phb
    phi_new = np.empty_like(phi_old)
    phi_new[0] = phi_old[0]                       # terrain does not change
    for k in range(nz):
        th_new = np.asarray(v['THM'][0, k], 'f8') + T0
        if theta_m == 0:
            qvf_old = 1.0 + R_V / R_D * qv_old[k]
            qvf_new = 1.0 + R_V / R_D * qv_new[k]
        else:                                     # THM already is moist theta
            qvf_old = qvf_new = 1.0
        alpha_old = (phi_old[k + 1] - phi_old[k]) / thickness(k, mut_old)
        p_old = P1000MB * (R_D * (th_old[k] + T0) * qvf_old / (P1000MB * alpha_old)) ** (CP / CV)
        p_new = p_old + c3h[k] * (mut_new - mut_old) + dload[k]
        alpha_new = R_D * th_new * qvf_new / P1000MB * (p_new / P1000MB) ** (-CV / CP)
        phi_new[k + 1] = phi_new[k] + alpha_new * thickness(k, mut_new)

    v['PH'][0] = (phi_new - phb).astype(v['PH'].dtype)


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
        wrf.set_auto_mask(False)
        pert.set_auto_mask(False)
        mu_old = np.asarray(wrf.variables['MU'][0], 'f8')
        th_old = np.asarray(wrf.variables['THM'][0], 'f8')
        qv_old = np.asarray(wrf.variables['QVAPOR'][0], 'f8')
        for pvar, wvar in TARGET.items():
            new = wrf.variables[wvar][:] + SCALE[pvar] * pert.variables[pvar][:]
            if wvar == 'QVAPOR':
                new = np.maximum(new, 0.0)
            wrf.variables[wvar][:] = new
        rebalance_ph(wrf, mu_old, th_old, qv_old)
    print('perts added, PH rebalanced')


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
