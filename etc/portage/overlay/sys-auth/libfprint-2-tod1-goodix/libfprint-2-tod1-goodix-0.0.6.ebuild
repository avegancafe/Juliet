# Juliet's local overlay, installed by juliet-bootstrap (setup-fingerprint).
# Modelled on ::gentoo's sys-auth/libfprint-2-tod1-broadcom.

EAPI=8

inherit udev

DESCRIPTION="Proprietary driver for Goodix 53xc fingerprint readers (Dell XPS)"
HOMEPAGE="https://launchpad.net/libfprint-2-tod1-goodix"
SRC_URI="http://dell.archive.canonical.com/updates/pool/public/libf/${PN}/${PN}_${PV}.orig.tar.gz"

LICENSE="Goodix-tod"
SLOT="0"
KEYWORDS="~amd64"

RESTRICT="bindist mirror strip"
QA_PREBUILT="*"

RDEPEND="sys-auth/libfprint[tod(-)]"

src_prepare() {
	default
	# fprintd runs as root, so the device needs no group of its own (and Gentoo
	# has no plugdev group by default).
	sed -i -e 's/, MODE="0660", GROUP="plugdev"//' \
		lib/udev/rules.d/60-libfprint-2-tod1-goodix.rules || die
}

src_install() {
	udev_dorules lib/udev/rules.d/60-libfprint-2-tod1-goodix.rules
	exeinto "/usr/$(get_libdir)/libfprint-2/tod-1"
	doexe usr/lib/x86_64-linux-gnu/libfprint-2/tod-1/libfprint-tod-goodix-53xc-${PV}.so
}

pkg_postinst() {
	udev_reload
}

pkg_postrm() {
	udev_reload
}
