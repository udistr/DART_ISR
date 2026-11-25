! DART software - Copyright UCAR. This open source software is provided
! by UCAR, "as is", without charge, subject to all terms of use at
! http://www.image.ucar.edu/DAReS/DART/DART_download
!
! $Id$

program text_to_obs

! Convert IMS (Israel Meteorological Service) station data, written as text by
! get_ims.py, into a DART observation sequence file.
!
! Each input line holds 12 white-space separated values:
!    code  lat  lon  elev(m)  year month day hour minute second  value  error
!
!    code 40 : 2-m temperature (K)        -> LAND_SFC_TEMPERATURE
!    code 41 : 10-m u wind (m/s)          -> LAND_SFC_U_WIND_COMPONENT
!    code 42 : 10-m v wind (m/s)          -> LAND_SFC_V_WIND_COMPONENT
!    code 43 : station pressure (Pa)      -> LAND_SFC_ALTIMETER (hPa)
!    code 83 : relative humidity (%)      -> LAND_SFC_RELATIVE_HUMIDITY (fraction)
!
! The codes are labels written by get_ims.py. The DART observation types are
! chosen here by name, so the output does not depend on how DART's obs_kind
! table happens to be numbered. These are the same types the MADIS mesonet
! converter writes, which the WRF model_mod evaluates from T2/U10/V10/Q2/PSFC.
! Station pressure is converted to an altimeter setting (as MADIS reports it),
! so that differences between station and model terrain height are handled by
! the altimeter forward operator.

use              types_mod, only : r8
use          utilities_mod, only : initialize_utilities, finalize_utilities, &
                                   open_file, close_file, error_handler, E_MSG, &
                                   find_namelist_in_file, check_namelist_read, &
                                   nmlfileunit, do_nml_file, do_nml_term
use       time_manager_mod, only : time_type, set_calendar_type, set_date, &
                                   operator(>=), get_time, GREGORIAN
use           location_mod, only : VERTISSURFACE
use       obs_sequence_mod, only : obs_sequence_type, obs_type, &
                                   static_init_obs_sequence, init_obs, write_obs_seq, &
                                   init_obs_sequence, get_num_obs, &
                                   set_copy_meta_data, set_qc_meta_data
use           obs_kind_mod, only : LAND_SFC_TEMPERATURE, LAND_SFC_U_WIND_COMPONENT, &
                                   LAND_SFC_V_WIND_COMPONENT, LAND_SFC_ALTIMETER, &
                                   LAND_SFC_RELATIVE_HUMIDITY
use  obs_def_altimeter_mod, only : compute_altimeter

implicit none

! namelist
character(len=256) :: text_input_file = 'data_ims/obs_seq_ims.txt'
character(len=256) :: obs_out_file    = 'data_ims/obs_seq_ims'
logical            :: debug           = .false.

namelist /text_to_obs_nml/ text_input_file, obs_out_file, debug

integer, parameter :: max_obs = 500000

character(len=256) :: input_line, msgstring
integer  :: iunit, rcio, code, otype, oday, osec
integer  :: nlines, nbad, nskip
integer  :: year, month, day, hour, minute, second
real(r8) :: lat, lon, elev, val, err, qc
logical  :: first_obs

type(obs_sequence_type) :: obs_seq
type(obs_type)          :: obs, prev_obs
type(time_type)         :: time_obs, prev_time

!----------------------------------------------------------------------

call initialize_utilities('text_to_obs')

call find_namelist_in_file("input.nml", "text_to_obs_nml", iunit)
read(iunit, nml = text_to_obs_nml, iostat = rcio)
call check_namelist_read(iunit, rcio, "text_to_obs_nml")
if (do_nml_file()) write(nmlfileunit, nml=text_to_obs_nml)
if (do_nml_term()) write(     *     , nml=text_to_obs_nml)

call set_calendar_type(GREGORIAN)

iunit = open_file(text_input_file, 'formatted', 'read')

call static_init_obs_sequence()
call init_obs(obs,      num_copies=1, num_qc=1)
call init_obs(prev_obs, num_copies=1, num_qc=1)
call init_obs_sequence(obs_seq, 1, 1, max_obs)
call set_copy_meta_data(obs_seq, 1, 'observation')
call set_qc_meta_data(obs_seq, 1, 'Data QC')

qc        = 0.0_r8      ! DART convention: 0 is good data
first_obs = .true.
nlines    = 0
nbad      = 0
nskip     = 0

obsloop: do

   read(iunit, "(A)", iostat=rcio) input_line
   if (rcio /= 0) exit obsloop
   nlines = nlines + 1
   if (len_trim(input_line) == 0) cycle obsloop

   read(input_line, *, iostat=rcio) code, lat, lon, elev, &
        year, month, day, hour, minute, second, val, err
   if (rcio /= 0) then
      nbad = nbad + 1
      if (debug) print *, 'unreadable line ', nlines, ': ', trim(input_line)
      cycle obsloop
   endif

   ! reject missing/invalid values (val /= val is true for NaN)
   if (val /= val .or. err /= err .or. err <= 0.0_r8 .or. &
       lat < -90.0_r8 .or. lat > 90.0_r8 .or. lon < -180.0_r8 .or. lon > 360.0_r8) then
      nbad = nbad + 1
      if (debug) print *, 'invalid values on line ', nlines, ': ', trim(input_line)
      cycle obsloop
   endif
   if (lon < 0.0_r8) lon = lon + 360.0_r8

   select case (code)
   case (40)                                   ! K
      otype = LAND_SFC_TEMPERATURE
   case (41)                                   ! m/s
      otype = LAND_SFC_U_WIND_COMPONENT
   case (42)                                   ! m/s
      otype = LAND_SFC_V_WIND_COMPONENT
   case (43)                                   ! station pressure Pa -> altimeter hPa
      otype = LAND_SFC_ALTIMETER
      val   = compute_altimeter(val * 0.01_r8, elev)
      err   = err * 0.01_r8
   case (83)                                   ! RH percent -> fraction
      otype = LAND_SFC_RELATIVE_HUMIDITY
      val   = val * 0.01_r8
      err   = err * 0.01_r8
   case default
      nskip = nskip + 1
      if (debug) print *, 'unknown code ', code, ' on line ', nlines
      cycle obsloop
   end select

   ! the observation time must be set BEFORE the observation is created
   time_obs = set_date(year, month, day, hour, minute, second)
   call get_time(time_obs, osec, oday)

   call create_3d_obs(lat, lon, elev, VERTISSURFACE, val, otype, err, oday, osec, qc, obs)
   call add_obs_to_seq(obs_seq, obs, time_obs, prev_obs, prev_time, first_obs)

enddo obsloop

call close_file(iunit)

write(msgstring, '(A,I8,A,I8,A,I6,A,I6,A)') 'read ', nlines, ' lines, created ', &
      get_num_obs(obs_seq), ' obs; ', nbad, ' invalid lines, ', nskip, ' unknown codes'
call error_handler(E_MSG, 'text_to_obs', msgstring)

if ( get_num_obs(obs_seq) > 0 ) then
   call write_obs_seq(obs_seq, obs_out_file)
else
   call error_handler(E_MSG, 'text_to_obs', 'no observations found, no output file written')
endif

call finalize_utilities()

contains

!-----------------------------------------------------------------------
! create one observation (single value, single QC, no extra metadata)

subroutine create_3d_obs(lat, lon, vval, vkind, obsv, otype, oerr, day, sec, qc, obs)

use obs_def_mod,      only : obs_def_type, set_obs_def_time, set_obs_def_type_of_obs, &
                             set_obs_def_error_variance, set_obs_def_location
use obs_sequence_mod, only : obs_type, set_obs_values, set_qc, set_obs_def
use time_manager_mod, only : set_time
use     location_mod, only : set_location

integer,        intent(in)    :: otype, vkind, day, sec
real(r8),       intent(in)    :: lat, lon, vval, obsv, oerr, qc
type(obs_type), intent(inout) :: obs

real(r8)           :: obs_val(1), qc_val(1)
type(obs_def_type) :: obs_def

call set_obs_def_location(obs_def, set_location(lon, lat, vval, vkind))
call set_obs_def_type_of_obs(obs_def, otype)
call set_obs_def_time(obs_def, set_time(sec, day))
call set_obs_def_error_variance(obs_def, oerr * oerr)
call set_obs_def(obs, obs_def)

obs_val(1) = obsv
call set_obs_values(obs, obs_val)
qc_val(1)  = qc
call set_qc(obs, qc_val)

end subroutine create_3d_obs

!-----------------------------------------------------------------------
! add an observation to the sequence, using the previous one to speed up
! the insertion when the times are in order

subroutine add_obs_to_seq(seq, obs, obs_time, prev_obs, prev_time, first_obs)

use obs_sequence_mod, only : obs_sequence_type, obs_type, insert_obs_in_seq

type(obs_sequence_type), intent(inout) :: seq
type(obs_type),          intent(inout) :: obs, prev_obs
type(time_type),         intent(in)    :: obs_time
type(time_type),         intent(inout) :: prev_time
logical,                 intent(inout) :: first_obs

if (first_obs) then
   call insert_obs_in_seq(seq, obs)
   first_obs = .false.
else
   if (obs_time >= prev_time) then
      call insert_obs_in_seq(seq, obs, prev_obs)
   else
      call insert_obs_in_seq(seq, obs)
   endif
endif

prev_obs  = obs
prev_time = obs_time

end subroutine add_obs_to_seq

end program text_to_obs

! <next few lines under version control, do not edit>
! $URL$
! $Id$
! $Revision$
! $Date$
