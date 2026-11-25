! DART software - Copyright UCAR. This open source software is provided
! by UCAR, "as is", without charge, subject to all terms of use at
! http://www.image.ucar.edu/DAReS/DART/DART_download
!
! $Id$

program pert_wrf_bc

! Rewrites the lateral boundary conditions of one ensemble member so that they
! start from the member's analysis and end at a (perturbed) state.
!
! Input files (current directory):
!   wrfinput_this : member analysis, valid at the start time t0      (read only)
!   wrfinput_next : (perturbed) state valid at the end time t1       (read only)
!   wrfbdy_this   : boundary file to modify, e.g. the ensemble-mean
!                   wrfbdy written by real.exe                       (OVERWRITTEN)
!
! wrfbdy_this may hold several boundary records between t0 and t1 (for
! example hourly ERA5 records in a 6-hour cycle).  For every time t in
! [t0, t1] the new mass-coupled boundary value is
!
!    B'(t) = B(t) + (1 - w) * d0 + w * d1,       w = (t - t0) / (t1 - t0)
!
! where B is the original boundary value, d0 = analysis - B(t0) and
! d1 = wrfinput_next - B(t1).  B' is evaluated at the start and end of every
! record and the tendencies are recomputed, so the temporal structure of the
! original boundaries is kept while the member's analysis increment fades out
! and its perturbation fades in.  With a single record this is identical to
! the original pert_wrf_bc.  t1 must coincide with the end of a record;
! records after t1 are not changed.
!
! WRF >= 4 conventions are used: potential temperature is read from THM (the
! T_B* arrays hold the prognostic theta, i.e. THM), and fields are coupled with
! the hybrid column mass c1*(MU+MUB)+c2 and the MAPFAC_UY/VX/MY map factors
! (see module_couple_uv).  Older files without these variables fall back to
! the original behaviour.

use               types_mod, only : r8, i8
use           utilities_mod, only : initialize_utilities, finalize_utilities, &
                                    error_handler, E_ERR, E_MSG, file_exist
use module_netcdf_interface, only : get_dims_cdf, get_var_3d_real_cdf, get_var_2d_real_cdf, &
                                    put_var_3d_real_cdf, put_var_2d_real_cdf, &
                                    get_times_cdf, put_time_cdf, variable_exist
use        module_couple_uv, only : couple_uvw, couple_mass, get_hybrid_coefs, first_existing
use         module_timediff, only : time_seconds

implicit none

character(len=*), parameter :: source = 'pert_wrf_bc.f90'

integer, parameter :: max_times = 100
integer, parameter :: num3d     = 12
logical, parameter :: debug     = .false.

character(len=80) :: this_file = 'wrfinput_this'
character(len=80) :: next_file = 'wrfinput_next'
character(len=80) :: bdy_file  = 'wrfbdy_this'
character(len=80) :: time_name

character(len=20) :: var3d(num3d), name_this, name_next
character(len=5)  :: bdyname(4), tenname(4)

character(len=19), dimension(max_times) :: thistime, nexttime, bdytime, thisbdytime, nextbdytime

character(len=512) :: msgstring, msgstring2

integer     :: ntimes_this, ntimes_next, ntimes_bdy, ntimes_tmp
integer     :: i0, i1, k, n, nx, ny, nz, fx, fy, fz, ndims, dims(4)
integer(i8) :: s0, s1
integer(i8) :: rec_start(max_times), rec_end(max_times)

real(r8), allocatable, dimension(:,:)   :: mu, mu_next, mub, msfu, msfv, msfm
real(r8), allocatable, dimension(:,:,:) :: u, v, w, u_next, v_next, w_next
real(r8), allocatable, dimension(:,:,:) :: full, full_next
real(r8), allocatable, dimension(:)     :: c1h, c2h, c1f, c2f

!----------------------------------------------------------------------

call initialize_utilities('pert_wrf_bc')

if ( .not. file_exist(this_file) .or. .not. file_exist(next_file) .or. &
     .not. file_exist(bdy_file) ) then
   call error_handler(E_ERR, 'pert_wrf_bc', &
        'wrfinput_this, wrfinput_next or wrfbdy_this is missing', source)
endif

bdyname(1) = '_BXS' ; tenname(1) = '_BTXS'   ! west
bdyname(2) = '_BXE' ; tenname(2) = '_BTXE'   ! east
bdyname(3) = '_BYS' ; tenname(3) = '_BTYS'   ! south
bdyname(4) = '_BYE' ; tenname(4) = '_BTYE'   ! north

var3d = (/ 'U     ', 'V     ', 'W     ', 'PH    ', 'T     ', 'QVAPOR', &
           'QCLOUD', 'QRAIN ', 'QICE  ', 'QSNOW ', 'QGRAUP', 'QNICE ' /)

!---------------------------------------------------------------------
! times: analysis (t0), end of the forecast (t1) and the boundary records

time_name = 'Times'
call get_times_cdf( this_file, time_name, thistime, ntimes_this, max_times, debug )
call get_times_cdf( next_file, time_name, nexttime, ntimes_next, max_times, debug )
call get_times_cdf( bdy_file,  time_name, bdytime,  ntimes_bdy,  max_times, debug )

time_name = 'md___thisbdytimee_x_t_d_o_m_a_i_n_m_e_t_a_data_'
call get_times_cdf( bdy_file, time_name, thisbdytime, ntimes_tmp, max_times, debug )
time_name = 'md___nextbdytimee_x_t_d_o_m_a_i_n_m_e_t_a_data_'
call get_times_cdf( bdy_file, time_name, nextbdytime, ntimes_tmp, max_times, debug )

s0 = time_seconds(thistime(1))
s1 = time_seconds(nexttime(1))

do k = 1, ntimes_bdy
   rec_start(k) = time_seconds(thisbdytime(k))
   rec_end(k)   = time_seconds(nextbdytime(k))
enddo

if ( s1 <= s0 ) then
   write(msgstring, *) 'wrfinput_next (', nexttime(1), ') must be later than wrfinput_this (', &
                       thistime(1), ')'
   call error_handler(E_ERR, 'pert_wrf_bc', msgstring, source)
endif

! boundary record that contains the analysis time
i0 = 0
do k = 1, ntimes_bdy
   if ( rec_start(k) <= s0 .and. s0 < rec_end(k) ) then
      i0 = k
      exit
   endif
enddo
if ( i0 == 0 ) then
   write(msgstring,  *) 'analysis time ', thistime(1), ' is not inside any boundary record'
   write(msgstring2, *) 'wrfbdy_this covers ', thisbdytime(1), ' to ', nextbdytime(ntimes_bdy)
   call error_handler(E_ERR, 'pert_wrf_bc', msgstring, source, text2=msgstring2)
endif

! boundary record that ends at the time of wrfinput_next
i1 = 0
do k = i0, ntimes_bdy
   if ( rec_end(k) == s1 ) then
      i1 = k
      exit
   endif
enddo
if ( i1 == 0 ) then
   write(msgstring,  *) 'time of wrfinput_next (', nexttime(1), &
                        ') is not the end of any boundary record'
   write(msgstring2, *) 'wrfbdy_this covers ', thisbdytime(1), ' to ', nextbdytime(ntimes_bdy)
   call error_handler(E_ERR, 'pert_wrf_bc', msgstring, source, text2=msgstring2)
endif

write(msgstring, '(A,I3,A,I3,A)') 'updating boundary records ', i0, ' to ', i1, &
                                  ' between '//thistime(1)//' and '//nexttime(1)
call error_handler(E_MSG, 'pert_wrf_bc', msgstring)

! If the analysis is not at the start of its record, that record now starts at
! t0 (as in update_wrf_bc).  rec_start keeps the original time because the
! stored boundary values still refer to it.
if ( s0 > rec_start(i0) ) then
   thisbdytime(i0) = thistime(1)
   time_name = 'md___thisbdytimee_x_t_d_o_m_a_i_n_m_e_t_a_data_'
   call put_time_cdf( bdy_file, time_name, thisbdytime(i0), i0, debug )
endif

!---------------------------------------------------------------------
! 2D fields: column mass and map factors

call get_dims_cdf( this_file, 'MU', dims, ndims, debug )
nx = dims(1)
ny = dims(2)

allocate(mu(nx,ny), mu_next(nx,ny), mub(nx,ny))
allocate(msfu(nx+1,ny), msfv(nx,ny+1), msfm(nx,ny))

call get_var_2d_real_cdf( this_file, 'MU',  mu,      nx, ny, 1, debug )
call get_var_2d_real_cdf( next_file, 'MU',  mu_next, nx, ny, 1, debug )
call get_var_2d_real_cdf( this_file, 'MUB', mub,     nx, ny, 1, debug )

call get_var_2d_real_cdf( this_file, trim(first_existing(this_file, 'MAPFAC_UY', 'MAPFAC_U')), &
                          msfu, nx+1, ny, 1, debug )
call get_var_2d_real_cdf( this_file, trim(first_existing(this_file, 'MAPFAC_VX', 'MAPFAC_V')), &
                          msfv, nx, ny+1, 1, debug )
call get_var_2d_real_cdf( this_file, trim(first_existing(this_file, 'MAPFAC_MY', 'MAPFAC_M')), &
                          msfm, nx, ny, 1, debug )

call get_dims_cdf( this_file, 'T', dims, ndims, debug )
nz = dims(3)
allocate(c1h(nz), c2h(nz), c1f(nz+1), c2f(nz+1))
call get_hybrid_coefs( this_file, nz, c1h, c2h, c1f, c2f )

!---------------------------------------------------------------------
! MU: the boundary arrays hold the perturbation column mass itself

call update_all_sides_2d('MU', mu, mu_next, nx, ny)

!---------------------------------------------------------------------
! winds

allocate(u(nx+1,ny,nz), v(nx,ny+1,nz), w(nx,ny,nz+1))
allocate(u_next(nx+1,ny,nz), v_next(nx,ny+1,nz), w_next(nx,ny,nz+1))

call get_var_3d_real_cdf( this_file, 'U', u,      nx+1, ny,   nz,   1, debug )
call get_var_3d_real_cdf( next_file, 'U', u_next, nx+1, ny,   nz,   1, debug )
call get_var_3d_real_cdf( this_file, 'V', v,      nx,   ny+1, nz,   1, debug )
call get_var_3d_real_cdf( next_file, 'V', v_next, nx,   ny+1, nz,   1, debug )
call get_var_3d_real_cdf( this_file, 'W', w,      nx,   ny,   nz+1, 1, debug )
call get_var_3d_real_cdf( next_file, 'W', w_next, nx,   ny,   nz+1, 1, debug )

call couple_uvw ( u,      v,      w,      mu,      mub, msfu, msfv, msfm, &
                  c1h, c2h, c1f, c2f, 1, nx, 1, ny, 1, nz )
call couple_uvw ( u_next, v_next, w_next, mu_next, mub, msfu, msfv, msfm, &
                  c1h, c2h, c1f, c2f, 1, nx, 1, ny, 1, nz )

!---------------------------------------------------------------------
! 3D fields

loop3d : do n = 1, num3d

   if ( .not. variable_exist(bdy_file, trim(var3d(n))//'_BXS') ) then
      call error_handler(E_MSG, 'pert_wrf_bc', 'no boundary arrays for '//trim(var3d(n))//', skipping')
      cycle loop3d
   endif

   select case (trim(var3d(n)))

   case ('U')
      call update_all_sides_3d('U', u, u_next, nx+1, ny,   nz,   .false.)
   case ('V')
      call update_all_sides_3d('V', v, v_next, nx,   ny+1, nz,   .false.)
   case ('W')
      call update_all_sides_3d('W', w, w_next, nx,   ny,   nz+1, .false.)

   case default
      name_this = var3d(n)
      name_next = var3d(n)
      if ( trim(var3d(n)) == 'T' ) then
         name_this = first_existing(this_file, 'THM', 'T')
         name_next = first_existing(next_file, 'THM', 'T')
         if ( name_this /= name_next ) then
            call error_handler(E_ERR, 'pert_wrf_bc', &
                 'THM is present in only one of wrfinput_this / wrfinput_next', source)
         endif
      endif

      if ( .not. variable_exist(this_file, trim(name_this)) .or. &
           .not. variable_exist(next_file, trim(name_next)) ) then
         call error_handler(E_MSG, 'pert_wrf_bc', trim(name_this)// &
              ' missing from wrfinput_this or wrfinput_next, skipping')
         cycle loop3d
      endif

      call get_dims_cdf( this_file, trim(name_this), dims, ndims, debug )
      fx = dims(1) ; fy = dims(2) ; fz = dims(3)

      allocate(full(fx,fy,fz), full_next(fx,fy,fz))
      call get_var_3d_real_cdf( this_file, trim(name_this), full,      fx, fy, fz, 1, debug )
      call get_var_3d_real_cdf( next_file, trim(name_next), full_next, fx, fy, fz, 1, debug )

      if ( trim(var3d(n)) == 'PH' ) then
         call couple_mass(full,      mu,      mub, c1f, c2f, fx, fy, fz)
         call couple_mass(full_next, mu_next, mub, c1f, c2f, fx, fy, fz)
      else
         call couple_mass(full,      mu,      mub, c1h, c2h, fx, fy, fz)
         call couple_mass(full_next, mu_next, mub, c1h, c2h, fx, fy, fz)
      endif

      ! moisture variables (QVAPOR onwards) must stay non-negative
      call update_all_sides_3d(trim(var3d(n)), full, full_next, fx, fy, fz, n >= 6)

      deallocate(full, full_next)

   end select

enddo loop3d

deallocate(mu, mu_next, mub, msfu, msfv, msfm)
deallocate(u, v, w, u_next, v_next, w_next)
deallocate(c1h, c2h, c1f, c2f)

call error_handler(E_MSG,'pert_wrf_bc','pert_wrf_bc terminated normally.')
call error_handler(E_MSG,'pert_wrf_bc','FINISHED pert_wrf_bc.')
call error_handler(E_MSG,'pert_wrf_bc','Finished successfully.',source)
call finalize_utilities()

!=====================================================================
contains
!=====================================================================

!---------------------------------------------------------------------
! All four boundaries of a 3D variable.  f_this / f_next are the coupled
! fields from wrfinput_this / wrfinput_next.

subroutine update_all_sides_3d(vname, f_this, f_next, fx, fy, fz, clip)

character(len=*), intent(in) :: vname
integer,          intent(in) :: fx, fy, fz
real(r8),         intent(in) :: f_this(fx, fy, fz), f_next(fx, fy, fz)
logical,          intent(in) :: clip

real(r8), allocatable :: slab_this(:,:,:), slab_next(:,:,:)
integer :: m, nd, bd(4)

do m = 1, 4
   ! 3D boundary arrays are (along, level, width, Time)
   call get_dims_cdf( bdy_file, trim(vname)//trim(bdyname(m)), bd, nd, debug )
   allocate(slab_this(bd(1), bd(2), bd(3)), slab_next(bd(1), bd(2), bd(3)))
   call extract_side_3d(f_this, fx, fy, fz, m, slab_this, bd(1), bd(2), bd(3))
   call extract_side_3d(f_next, fx, fy, fz, m, slab_next, bd(1), bd(2), bd(3))
   call update_records_3d(trim(vname)//trim(bdyname(m)), trim(vname)//trim(tenname(m)), &
                          slab_this, slab_next, bd(1), bd(2), bd(3), clip)
   deallocate(slab_this, slab_next)
enddo

end subroutine update_all_sides_3d

!---------------------------------------------------------------------
! All four boundaries of a 2D variable (MU).

subroutine update_all_sides_2d(vname, f_this, f_next, fx, fy)

character(len=*), intent(in) :: vname
integer,          intent(in) :: fx, fy
real(r8),         intent(in) :: f_this(fx, fy), f_next(fx, fy)

real(r8), allocatable :: slab_this(:,:), slab_next(:,:)
integer :: m, nd, bd(4)

do m = 1, 4
   ! 2D boundary arrays are (along, width, Time)
   call get_dims_cdf( bdy_file, trim(vname)//trim(bdyname(m)), bd, nd, debug )
   allocate(slab_this(bd(1), bd(2)), slab_next(bd(1), bd(2)))
   call extract_side_2d(f_this, fx, fy, m, slab_this, bd(1), bd(2))
   call extract_side_2d(f_next, fx, fy, m, slab_next, bd(1), bd(2))
   call update_records_2d(trim(vname)//trim(bdyname(m)), trim(vname)//trim(tenname(m)), &
                          slab_this, slab_next, bd(1), bd(2))
   deallocate(slab_this, slab_next)
enddo

end subroutine update_all_sides_2d

!---------------------------------------------------------------------
! Boundary slab of side m (1=west, 2=east, 3=south, 4=north) of f(fx,fy,fz).
! West/east slabs are (along=fy, level, width); south/north (along=fx, level, width).

subroutine extract_side_3d(f, fx, fy, fz, m, slab, n1, n2, n3)

integer,  intent(in)  :: fx, fy, fz, m, n1, n2, n3
real(r8), intent(in)  :: f(fx, fy, fz)
real(r8), intent(out) :: slab(n1, n2, n3)

integer :: i, j, kz, l

if ( n2 /= fz .or. ((m <= 2) .and. (n1 /= fy .or. n3 > fx)) .or. &
                   ((m >= 3) .and. (n1 /= fx .or. n3 > fy)) ) then
   write(msgstring, *) 'boundary dims ', n1, n2, n3, ' do not match field dims ', fx, fy, fz
   call error_handler(E_ERR, 'extract_side_3d', msgstring, source)
endif

do l = 1, n3
   do kz = 1, n2
      select case (m)
      case (1)                                  ! west
         do j = 1, n1 ; slab(j, kz, l) = f(l,        j, kz) ; enddo
      case (2)                                  ! east
         do j = 1, n1 ; slab(j, kz, l) = f(fx+1-l,   j, kz) ; enddo
      case (3)                                  ! south
         do i = 1, n1 ; slab(i, kz, l) = f(i,        l, kz) ; enddo
      case (4)                                  ! north
         do i = 1, n1 ; slab(i, kz, l) = f(i,   fy+1-l, kz) ; enddo
      end select
   enddo
enddo

end subroutine extract_side_3d

!---------------------------------------------------------------------

subroutine extract_side_2d(f, fx, fy, m, slab, n1, n3)

integer,  intent(in)  :: fx, fy, m, n1, n3
real(r8), intent(in)  :: f(fx, fy)
real(r8), intent(out) :: slab(n1, n3)

integer :: i, j, l

if ( ((m <= 2) .and. (n1 /= fy .or. n3 > fx)) .or. &
     ((m >= 3) .and. (n1 /= fx .or. n3 > fy)) ) then
   write(msgstring, *) 'boundary dims ', n1, n3, ' do not match field dims ', fx, fy
   call error_handler(E_ERR, 'extract_side_2d', msgstring, source)
endif

do l = 1, n3
   select case (m)
   case (1) ; do j = 1, n1 ; slab(j, l) = f(l,      j)      ; enddo
   case (2) ; do j = 1, n1 ; slab(j, l) = f(fx+1-l, j)      ; enddo
   case (3) ; do i = 1, n1 ; slab(i, l) = f(i,      l)      ; enddo
   case (4) ; do i = 1, n1 ; slab(i, l) = f(i,      fy+1-l) ; enddo
   end select
enddo

end subroutine extract_side_2d

!---------------------------------------------------------------------
! Rewrite records i0..i1 of one 3D boundary array (value + tendency) with
!   B'(t) = B(t) + (1-w(t))*d0 + w(t)*d1
! a_this/a_next: coupled boundary slabs of the analysis (t0) and next state (t1).

subroutine update_records_3d(bname, tname, a_this, a_next, n1, n2, n3, clip)

character(len=*), intent(in) :: bname, tname
integer,          intent(in) :: n1, n2, n3
real(r8),         intent(in) :: a_this(n1, n2, n3), a_next(n1, n2, n3)
logical,          intent(in) :: clip

real(r8), allocatable, dimension(:,:,:) :: bval, tend, d0, d1, bstart, bend
integer     :: kr
integer(i8) :: ts, te
real(r8)    :: w_start, w_end

allocate(bval(n1,n2,n3), tend(n1,n2,n3), d0(n1,n2,n3), d1(n1,n2,n3), &
         bstart(n1,n2,n3), bend(n1,n2,n3))

! departure of the analysis from the original boundary state at t0
call get_var_3d_real_cdf( bdy_file, bname, bval, n1, n2, n3, i0, debug )
call get_var_3d_real_cdf( bdy_file, tname, tend, n1, n2, n3, i0, debug )
d0 = a_this - (bval + tend*real(s0 - rec_start(i0), r8))

! departure of wrfinput_next from the original boundary state at t1
call get_var_3d_real_cdf( bdy_file, bname, bval, n1, n2, n3, i1, debug )
call get_var_3d_real_cdf( bdy_file, tname, tend, n1, n2, n3, i1, debug )
d1 = a_next - (bval + tend*real(rec_end(i1) - rec_start(i1), r8))

do kr = i0, i1
   call get_var_3d_real_cdf( bdy_file, bname, bval, n1, n2, n3, kr, debug )
   call get_var_3d_real_cdf( bdy_file, tname, tend, n1, n2, n3, kr, debug )

   ts = max(rec_start(kr), s0)
   te = rec_end(kr)
   w_start = real(ts - s0, r8) / real(s1 - s0, r8)
   w_end   = real(te - s0, r8) / real(s1 - s0, r8)

   bstart = bval + tend*real(ts - rec_start(kr), r8) + (1.0_r8 - w_start)*d0 + w_start*d1
   bend   = bval + tend*real(te - rec_start(kr), r8) + (1.0_r8 - w_end  )*d0 + w_end  *d1

   if (clip) then
      bstart = max(0.0_r8, bstart)
      bend   = max(0.0_r8, bend)
   endif

   tend = (bend - bstart) / real(te - ts, r8)

   call put_var_3d_real_cdf( bdy_file, bname, bstart, n1, n2, n3, kr, debug )
   call put_var_3d_real_cdf( bdy_file, tname, tend,   n1, n2, n3, kr, debug )
enddo

deallocate(bval, tend, d0, d1, bstart, bend)

end subroutine update_records_3d

!---------------------------------------------------------------------

subroutine update_records_2d(bname, tname, a_this, a_next, n1, n3)

character(len=*), intent(in) :: bname, tname
integer,          intent(in) :: n1, n3
real(r8),         intent(in) :: a_this(n1, n3), a_next(n1, n3)

real(r8), allocatable, dimension(:,:) :: bval, tend, d0, d1, bstart, bend
integer     :: kr
integer(i8) :: ts, te
real(r8)    :: w_start, w_end

allocate(bval(n1,n3), tend(n1,n3), d0(n1,n3), d1(n1,n3), bstart(n1,n3), bend(n1,n3))

call get_var_2d_real_cdf( bdy_file, bname, bval, n1, n3, i0, debug )
call get_var_2d_real_cdf( bdy_file, tname, tend, n1, n3, i0, debug )
d0 = a_this - (bval + tend*real(s0 - rec_start(i0), r8))

call get_var_2d_real_cdf( bdy_file, bname, bval, n1, n3, i1, debug )
call get_var_2d_real_cdf( bdy_file, tname, tend, n1, n3, i1, debug )
d1 = a_next - (bval + tend*real(rec_end(i1) - rec_start(i1), r8))

do kr = i0, i1
   call get_var_2d_real_cdf( bdy_file, bname, bval, n1, n3, kr, debug )
   call get_var_2d_real_cdf( bdy_file, tname, tend, n1, n3, kr, debug )

   ts = max(rec_start(kr), s0)
   te = rec_end(kr)
   w_start = real(ts - s0, r8) / real(s1 - s0, r8)
   w_end   = real(te - s0, r8) / real(s1 - s0, r8)

   bstart = bval + tend*real(ts - rec_start(kr), r8) + (1.0_r8 - w_start)*d0 + w_start*d1
   bend   = bval + tend*real(te - rec_start(kr), r8) + (1.0_r8 - w_end  )*d0 + w_end  *d1
   tend   = (bend - bstart) / real(te - ts, r8)

   call put_var_2d_real_cdf( bdy_file, bname, bstart, n1, n3, kr, debug )
   call put_var_2d_real_cdf( bdy_file, tname, tend,   n1, n3, kr, debug )
enddo

deallocate(bval, tend, d0, d1, bstart, bend)

end subroutine update_records_2d

end program pert_wrf_bc

! <next few lines under version control, do not edit>
! $URL$
! $Id$
! $Revision$
! $Date$
