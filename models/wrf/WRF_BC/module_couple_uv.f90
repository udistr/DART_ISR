! DART software - Copyright UCAR. This open source software is provided
! by UCAR, "as is", without charge, subject to all terms of use at
! http://www.image.ucar.edu/DAReS/DART/DART_download
!
! $Id$

MODULE module_couple_uv

! Mass-coupling of WRF fields, as WRF does it for its lateral boundary arrays
! (WRF dyn_em/module_big_step_utilities_em.F, subroutine couple):
!
!   U          : u  * (c1h*muu + c2h) / msfuy
!   V          : v  * (c1h*muv + c2h) / msfvx
!   W          : w  * (c1f*mut + c2f) / msfty
!   PH         : ph * (c1f*mut + c2f)
!   THM, Q*    : x  * (c1h*mut + c2h)
!
! mut = MU + MUB; muu/muv are mut averaged to the u/v points.  With the
! terrain-following coordinate (or files without C1H etc.) c1 = 1 and c2 = 0,
! which reduces to the original DART coupling.

  use               types_mod, only : r8
  use module_netcdf_interface, only : get_var_1d_real_cdf, variable_exist

CONTAINS

  !------------------------------------------------------------------------
  ! Couple u, v and w (in place).  u(we+1,sn,nz), v(we,sn+1,nz), w(we,sn,nz+1)

  SUBROUTINE couple_uvw ( u, v, w, mu, mub,  msfu, msfv, msfm, &
                          c1h, c2h, c1f, c2f, &
                          ids, ide, jds, jde, kds, kde )

    IMPLICIT NONE

    INTEGER, INTENT(IN) :: ids, ide, jds, jde, kds, kde

    REAL(r8), DIMENSION(ids:ide+1, jds:jde  , kds:kde),   INTENT(INOUT) :: u
    REAL(r8), DIMENSION(ids:ide  , jds:jde+1, kds:kde),   INTENT(INOUT) :: v
    REAL(r8), DIMENSION(ids:ide  , jds:jde,   kds:kde+1), INTENT(INOUT) :: w
    REAL(r8), DIMENSION(ids:ide+1, jds:jde  ),            INTENT(IN)    :: msfu
    REAL(r8), DIMENSION(ids:ide  , jds:jde+1),            INTENT(IN)    :: msfv
    REAL(r8), DIMENSION(ids:ide  , jds:jde  ),            INTENT(IN)    :: msfm
    REAL(r8), DIMENSION(ids:ide  , jds:jde  ),            INTENT(IN)    :: mu, mub
    REAL(r8), DIMENSION(kds:kde),                         INTENT(IN)    :: c1h, c2h
    REAL(r8), DIMENSION(kds:kde+1),                       INTENT(IN)    :: c1f, c2f

    REAL(r8), ALLOCATABLE, DIMENSION(:, :) :: muu, muv, muw

    allocate(muu(ids:ide+1, jds:jde  ))
    allocate(muv(ids:ide  , jds:jde+1))
    allocate(muw(ids:ide  , jds:jde  ))

    CALL calc_mu_uvw ( mu, mub, muu, muv, muw, ids, ide, jds, jde )

    CALL couple ( muu, u, msfu, c1h, c2h, ids, ide+1, jds, jde,   kds, kde   )
    CALL couple ( muv, v, msfv, c1h, c2h, ids, ide,   jds, jde+1, kds, kde   )
    CALL couple ( muw, w, msfm, c1f, c2f, ids, ide,   jds, jde,   kds, kde+1 )

    deallocate(muu, muv, muw)

  END SUBROUTINE couple_uvw

  !------------------------------------------------------------------------
  ! Couple a mass-point field (THM, QVAPOR, ..., or PH on full levels) in place:
  ! field = field * (c1*(mu+mub) + c2).  No map factor, as in WRF.

  SUBROUTINE couple_mass ( field, mu, mub, c1, c2, nx, ny, nz )

    IMPLICIT NONE

    INTEGER,  INTENT(IN)    :: nx, ny, nz
    REAL(r8), INTENT(INOUT) :: field(nx, ny, nz)
    REAL(r8), INTENT(IN)    :: mu(nx, ny), mub(nx, ny)
    REAL(r8), INTENT(IN)    :: c1(nz), c2(nz)

    INTEGER :: i, j, k

    DO k=1,nz
       DO j=1,ny
          DO i=1,nx
             field(i,j,k) = field(i,j,k)*(c1(k)*(mu(i,j)+mub(i,j)) + c2(k))
          ENDDO
       ENDDO
    ENDDO

  END SUBROUTINE couple_mass

  !------------------------------------------------------------------------
  ! Hybrid vertical coordinate coefficients for nz mass levels.
  ! Files without C1H/C2H/C1F/C2F (WRF < 3.9) use the terrain-following values.

  SUBROUTINE get_hybrid_coefs ( fname, nz, c1h, c2h, c1f, c2f )

    IMPLICIT NONE

    CHARACTER(len=80), INTENT(IN)  :: fname
    INTEGER,           INTENT(IN)  :: nz
    REAL(r8),          INTENT(OUT) :: c1h(nz), c2h(nz), c1f(nz+1), c2f(nz+1)

    IF ( variable_exist(fname, 'C1H') .and. variable_exist(fname, 'C2H') .and. &
         variable_exist(fname, 'C1F') .and. variable_exist(fname, 'C2F') ) THEN
       CALL get_var_1d_real_cdf( fname, 'C1H', c1h, nz,   1, .false. )
       CALL get_var_1d_real_cdf( fname, 'C2H', c2h, nz,   1, .false. )
       CALL get_var_1d_real_cdf( fname, 'C1F', c1f, nz+1, 1, .false. )
       CALL get_var_1d_real_cdf( fname, 'C2F', c2f, nz+1, 1, .false. )
    ELSE
       c1h = 1.0_r8 ; c2h = 0.0_r8
       c1f = 1.0_r8 ; c2f = 0.0_r8
    ENDIF

  END SUBROUTINE get_hybrid_coefs

  !------------------------------------------------------------------------
  ! Return name1 if it exists in the file, otherwise name2.  Used to prefer
  ! WRF's directional map factors (MAPFAC_UY, MAPFAC_VX, MAPFAC_MY) and THM.

  FUNCTION first_existing ( fname, name1, name2 ) RESULT(name)

    IMPLICIT NONE

    CHARACTER(len=80), INTENT(IN) :: fname
    CHARACTER(len=*),  INTENT(IN) :: name1, name2
    CHARACTER(len=20)             :: name

    IF ( variable_exist(fname, trim(name1)) ) THEN
       name = name1
    ELSE
       name = name2
    ENDIF

  END FUNCTION first_existing

  !------------------------------------------------------------------------

  SUBROUTINE calc_mu_uvw ( mu, mub, muu, muv, muw, &
       ids, ide, jds, jde )

    IMPLICIT NONE

    INTEGER, INTENT(IN) :: ids, ide, jds, jde

    REAL(r8), DIMENSION(ids:ide, jds:jde),     INTENT(IN)  :: mu,  mub

    REAL(r8), DIMENSION(ids:ide+1, jds:jde  ), INTENT(OUT) :: muu
    REAL(r8), DIMENSION(ids:ide  , jds:jde+1), INTENT(OUT) :: muv
    REAL(r8), DIMENSION(ids:ide  , jds:jde  ), INTENT(OUT) :: muw

    REAL(r8), DIMENSION(ids-1:ide+1, jds-1:jde+1) :: mut

    INTEGER :: i, j

    DO j=jds,jde
       DO i=ids,ide
          mut(i,j) = mu(i,j)+mub(i,j)
       ENDDO

       mut(ids-1,j) = mut(ids,j)
       mut(ide+1,j) = mut(ide,j)
    ENDDO

    DO i=ids-1,ide+1
       mut(i,jds-1)=mut(i,jds)
       mut(i,jde+1)=mut(i,jde)
    ENDDO

    DO j=jds,jde
       DO i=ids,ide+1
          muu(i,j) = 0.5_r8*(mut(i,j)+mut(i-1,j))
       ENDDO
    ENDDO

    DO j=jds,jde+1
       DO i=ids,ide
          muv(i,j) = 0.5_r8*(mut(i,j)+mut(i,j-1))
       ENDDO
    ENDDO

    DO j=jds,jde
       DO i=ids,ide
          muw(i,j) = mut(i,j)
       ENDDO
    ENDDO

  END SUBROUTINE calc_mu_uvw

  !------------------------------------------------------------------------

  SUBROUTINE couple ( mut, field, msf, c1, c2, &
       ids, ide, jds, jde, kds, kde )

    IMPLICIT NONE

    INTEGER, INTENT(IN) :: ids, ide, jds, jde, kds, kde

    REAL(r8), DIMENSION(ids:ide, jds:jde),          INTENT(IN   ) :: mut, msf
    REAL(r8), DIMENSION(ids:ide, jds:jde, kds:kde), INTENT(INOUT) :: field
    REAL(r8), DIMENSION(kds:kde),                   INTENT(IN   ) :: c1, c2

    INTEGER :: i, j, k

    DO j=jds,jde
       DO k=kds,kde
          DO i=ids,ide
             field(i,j,k)=field(i,j,k)*(c1(k)*mut(i,j)+c2(k))/msf(i,j)
          ENDDO
       ENDDO
    ENDDO

  END SUBROUTINE couple

END MODULE module_couple_uv

! <next few lines under version control, do not edit>
! $URL$
! $Id$
! $Revision$
! $Date$
