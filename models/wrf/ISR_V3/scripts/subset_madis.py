"""Cut the MADIS files of an analysis window down to the reports near the domain.

usage: python subset_madis.py input.nml MADIS_DIR OUT_DIR YYYYMMDD_HH00 [...]

The MADIS files are global, and the DART MADIS converters slow down with the
number of reports (every report is inserted into a time-ordered list; one hour
of global mesonet data takes many minutes), although only a few percent of the
reports are inside the domain. For every hour given and every MADIS directory
that madis_conv.csh reads, this script writes

    OUT_DIR/<type dir>/<hour>        from    MADIS_DIR/<type dir>/<hour>[.gz]

keeping only the reports (records along recNum) inside the
&obs_sequence_tool_nml box of input.nml (min_lat, max_lat, min_lon, max_lon)
plus a margin. obs_sequence_tool trims to the exact box when get_obs.csh merges
the converted files, so the observations are the same as with the full files
(only reports with identical times can come out in a different order).

Every variable whose first dimension is recNum is subset; all other variables,
dimensions and attributes are copied unchanged. The converters read only
per-record variables. Each file is read into memory once: netCDF-3 interleaves
the record variables, and reading them one by one from the (shared) file
system reads the whole file again for every variable.

If a file cannot be subset, OUT_DIR gets the full file instead (a link to it).
OUT_DIR is built under a temporary name and renamed at the end, so it is
either complete or absent. The exit status is not zero only if nothing could
be done (e.g. input.nml has no box); get_obs.csh then uses the full files.
"""
import gzip
import os
import re
import shutil
import sys
import traceback

import numpy as np
import netCDF4 as nc

MARGIN = 0.5                     # degrees added around the box
TYPE_DIRS = ('point/acars/netcdf', 'point/maritime/netcdf', 'point/metar/netcdf',
             'point/profiler/netcdf', 'point/raob/netcdf', 'point/HDW/netcdf',
             'point/HDW1h/netcdf', 'LDAD/mesonet/netCDF')
LAT_NAMES = ('latitude', 'staLat', 'obLat', 'lat')
LON_NAMES = ('longitude', 'staLon', 'obLon', 'lon')


def read_box(nml_file):
    text = open(nml_file).read()
    block = re.search(r'&obs_sequence_tool_nml(.*?)\n\s*/', text, re.S | re.I).group(1)
    get = lambda key: float(re.search(key + r'\s*=\s*([-+0-9.eE]+)', block, re.I).group(1))
    return get('min_lat'), get('max_lat'), get('min_lon'), get('max_lon')


def record_var(ds, names):
    for name in names:
        if name in ds.variables and ds.variables[name].dimensions[:1] == ('recNum',):
            return name
    raise KeyError('no per-record variable among %s' % (names,))


def inside(lat, lon, box):
    lat0, lat1, lon0, lon1 = box
    lon = np.mod(lon, 360.0)
    w0, w1 = lon0 % 360.0 - MARGIN, lon1 % 360.0 + MARGIN
    if w0 <= w1:
        in_lon = (lon >= w0) & (lon <= w1)
    else:                                   # box crosses 0E
        in_lon = (lon >= w0) | (lon <= w1)
    return (lat >= lat0 - MARGIN) & (lat <= lat1 + MARGIN) & in_lon


def subset(buf, dst_file, box):
    """Write the records of the netCDF file in memory buf that are inside box."""
    with nc.Dataset('madis.nc', memory=buf) as src:
        src.set_auto_maskandscale(False)
        lat = np.asarray(src.variables[record_var(src, LAT_NAMES)][:], 'f8')
        lon = np.asarray(src.variables[record_var(src, LON_NAMES)][:], 'f8')
        idx = np.nonzero(inside(lat, lon, box))[0]

        tmp = dst_file + '.tmp'
        with nc.Dataset(tmp, 'w', format=src.data_model) as dst:
            dst.setncatts({a: src.getncattr(a) for a in src.ncattrs()})
            for name, dim in src.dimensions.items():
                size = None if dim.isunlimited() else (len(idx) if name == 'recNum' else len(dim))
                dst.createDimension(name, size)
            for name, var in src.variables.items():
                fill = var.getncattr('_FillValue') if '_FillValue' in var.ncattrs() else None
                out = dst.createVariable(name, var.datatype, var.dimensions, fill_value=fill)
                out.setncatts({a: var.getncattr(a) for a in var.ncattrs() if a != '_FillValue'})
                out.set_auto_maskandscale(False)
                if var.dimensions[:1] == ('recNum',):
                    if len(idx):
                        out[0:len(idx)] = var[:][idx]
                else:
                    out[:] = var[:]
        os.rename(tmp, dst_file)
    return len(idx), len(lat)


def main(nml_file, madis_dir, out_dir, hours):
    box = read_box(nml_file)
    out_dir = out_dir.rstrip('/')
    part = out_dir + '.part'
    shutil.rmtree(part, ignore_errors=True)
    os.makedirs(part)

    for type_dir in TYPE_DIRS:
        for hour in hours:
            src = os.path.join(madis_dir, type_dir, hour)
            gzipped = not os.path.exists(src) and os.path.exists(src + '.gz')
            if gzipped:
                src += '.gz'
            elif not os.path.exists(src):
                continue
            os.makedirs(os.path.join(part, type_dir), exist_ok=True)
            dst = os.path.join(part, type_dir, hour)
            try:
                with (gzip.open if gzipped else open)(src, 'rb') as f:
                    buf = f.read()
                kept, total = subset(buf, dst, box)
                print('%s: kept %d of %d reports' % (src, kept, total))
            except Exception:
                traceback.print_exc()
                for f in (dst, dst + '.tmp'):
                    if os.path.lexists(f):
                        os.remove(f)
                if gzipped:
                    with gzip.open(src, 'rb') as fin, open(dst, 'wb') as fout:
                        shutil.copyfileobj(fin, fout)
                else:
                    os.symlink(os.path.abspath(src), dst)
                print('WARNING: could not subset %s; the full file is used' % src)

    shutil.rmtree(out_dir, ignore_errors=True)
    os.rename(part, out_dir)


if __name__ == '__main__':
    if len(sys.argv) < 5:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:])
