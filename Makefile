include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-frr
LUCI_TITLE:=LuCI support for FRR routing suite
LUCI_DEPENDS:=+luci-base +rpcd-mod-ucode +ucode-mod-fs +ucode-mod-uci +frr +frr-zebra +frr-watchfrr +frr-staticd
LUCI_PKGARCH:=all
PKG_VERSION:=1.1.0
PKG_RELEASE:=1
PKG_LICENSE:=GPL-3.0-or-later

include $(TOPDIR)/feeds/luci/luci.mk

define Package/luci-app-frr/conffiles
/etc/config/frr
endef

define Build/Configure
	chmod 0755 $(PKG_BUILD_DIR)/root/usr/sbin/frr-uci-export \
		$(PKG_BUILD_DIR)/root/usr/libexec/luci-frr/vtysh-query
endef

define Package/luci-app-frr/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || {
	chmod 0755 /usr/sbin/frr-uci-export /usr/libexec/luci-frr/vtysh-query 2>/dev/null
	chmod 0600 /etc/config/frr 2>/dev/null
	rm -f /tmp/luci-indexcache.*
	rm -rf /tmp/luci-modulecache/
	/etc/init.d/rpcd restart 2>/dev/null || /etc/init.d/rpcd reload 2>/dev/null
	exit 0
}
endef

define Package/luci-app-frr/postrm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || {
	rm -f /tmp/luci-indexcache.*
	rm -rf /tmp/luci-modulecache/
	/etc/init.d/rpcd restart 2>/dev/null || /etc/init.d/rpcd reload 2>/dev/null
	exit 0
}
endef

# call BuildPackage - OpenWrt buildroot signature
