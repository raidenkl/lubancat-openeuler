%global debug_package %{nil}
%global __os_install_post %{nil}

Name:           camera-engine-rkaiq-rk356x
Version:        6.9.0
Release:        1.lbc5.rk356x
Summary:        Rockchip ISP 3A engine (rkaiq) for RK356x / LubanCat 0/1/2
License:        GPL-2.0-or-later
URL:            https://github.com/rockchip-linux/camera_engine_rkaiq
BuildArch:      aarch64
AutoReqProv:    no
Requires:       glibc >= 2.17
Requires:       libstdc++
Requires(post): systemd
Requires(preun): systemd
Conflicts:      camera-engine-rkaiq
Conflicts:      camera-engine-rkaiq-rk3576

%description
RKAIQ 3A server (AE/AWB/AF) plus librkaiq and the IQ tuning database for
Rockchip RK356x (rkisp_v21 on LubanCat 0/1/2, both RK3566 and RK3568).

This is the rk356x build (ISP_HW_V21); it conflicts with the rk3588 and rk3576
packages because all of them install /usr/bin/rkaiq_3A_server and /etc/iqfiles.

The 36 IQ json files shipped by the vendor SDK (camera_engine_rkaiq_rk3568)
are bundled, covering 23 sensors: gc02m2, gc08a8, gc2053, gc2093, gc2385,
gc4653, gc4663, gc5025, gc5035, gc8034, hi556, hi846, imx415, os04a10,
os08a10, ov13850, ov5648, ov5670, ov5695, ov8858, s5k5e9, sc200ai, sp250a.

Note: the imx415 entry is imx415_CMK-OT1522-FG3_CS-P1150-IRC-8M-FAU.json
(3840x2160). Pick the json whose module name matches the board's camera module.

%install
rm -rf %{buildroot}
install -Dm755 %{_sourcedir}/camera-engine-rkaiq-rk356x/usr/bin/rkaiq_3A_server   %{buildroot}/usr/bin/rkaiq_3A_server
install -Dm755 %{_sourcedir}/camera-engine-rkaiq-rk356x/usr/bin/rkaiq_tool_server %{buildroot}/usr/bin/rkaiq_tool_server
install -Dm755 %{_sourcedir}/camera-engine-rkaiq-rk356x/usr/lib/librkaiq.so       %{buildroot}/usr/lib64/librkaiq.so
install -Dm755 %{_sourcedir}/camera-engine-rkaiq-rk356x/usr/lib/libIspFec.so      %{buildroot}/usr/lib64/libIspFec.so
install -Dm755 %{_sourcedir}/camera-engine-rkaiq-rk356x/usr/lib/libsmartIr.so     %{buildroot}/usr/lib64/libsmartIr.so
install -Dm755 %{_sourcedir}/camera-engine-rkaiq-rk356x/usr/lib/librkrawstream.so %{buildroot}/usr/lib64/librkrawstream.so
install -d %{buildroot}/etc/iqfiles
install -m644 %{_sourcedir}/camera-engine-rkaiq-rk356x/etc/iqfiles/*.json %{buildroot}/etc/iqfiles/
install -Dm644 %{_sourcedir}/rkaiq_3A.service %{buildroot}/usr/lib/systemd/system/rkaiq_3A.service

%post
/usr/sbin/ldconfig || :
/usr/bin/systemctl daemon-reload >/dev/null 2>&1 || :
/usr/bin/systemctl enable --now rkaiq_3A.service >/dev/null 2>&1 || :

%preun
if [ "$1" -eq 0 ]; then
    /usr/bin/systemctl disable --now rkaiq_3A.service >/dev/null 2>&1 || :
fi

%postun
/usr/sbin/ldconfig || :
/usr/bin/systemctl daemon-reload >/dev/null 2>&1 || :

%files
%defattr(-,root,root,-)
/usr/bin/rkaiq_3A_server
/usr/bin/rkaiq_tool_server
/usr/lib64/librkaiq.so
/usr/lib64/libIspFec.so
/usr/lib64/libsmartIr.so
/usr/lib64/librkrawstream.so
/etc/iqfiles/*.json
/usr/lib/systemd/system/rkaiq_3A.service

%changelog
* Mon Dec 07 2026 LubanCat openEuler Port <dev@localhost> - 6.9.0-1.lbc5.rk356x
- Initial rk356x package: rkaiq 3A server (rkisp_v21) + librkaiq + 36 vendor IQ json
  (extracted from camera_engine_rkaiq_rk3568_arm64.deb)
