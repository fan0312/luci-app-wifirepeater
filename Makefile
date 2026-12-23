include $(TOPDIR)/rules.mk

PKG_NAME:=wifirepeater
PKG_VERSION:=1.10.4
PKG_RELEASE:=1
PKG_LICENSE:=MIT
PKG_LICENSE_FILES:=LICENSE
PKG_MAINTAINER:=WiFi Repeater contributors
include $(INCLUDE_DIR)/package.mk

define Package/wifirepeater
  PKGARCH:=all
  SECTION:=net
  CATEGORY:=Network
  SUBMENU:=Wireless
  TITLE:=WiFi repeater with automatic upstream node failover
  DEPENDS:=+iw +jsonfilter +ubus +uci
endef

define Package/wifirepeater/description
  WiFi repeater uplink manager with selectable WiFi adapter, priority ordered
  upstream nodes, link/gateway probing and automatic failover on node loss.
  It manages only its own STA interface; APs, SSIDs and radio channel settings
  stay in OpenWrt's normal wireless configuration. The runtime manager uses
  netifd, wifi-scripts and wpa_supplicant. A wpad/wpa_supplicant package and
  the standard wan firewall zone (or a fallback NAT zone) are required.
endef

define Package/wifirepeater/conffiles
/etc/config/wifirepeater
endef

define Package/wifirepeater/install
	$(INSTALL_DIR) $(1)/etc/config $(1)/etc/init.d $(1)/usr/sbin $(1)/usr/share/wifirepeater
	$(INSTALL_CONF) ./files/etc/config/wifirepeater $(1)/etc/config/wifirepeater
	$(INSTALL_BIN) ./files/etc/init.d/wifirepeater $(1)/etc/init.d/wifirepeater
	$(INSTALL_BIN) ./files/usr/sbin/wifirepeaterd $(1)/usr/sbin/wifirepeaterd
	$(INSTALL_BIN) ./files/usr/sbin/wifirepeater $(1)/usr/sbin/wifirepeater
	$(INSTALL_DATA) ./files/usr/share/wifirepeater/common.sh $(1)/usr/share/wifirepeater/common.sh
endef

define Package/wifirepeater/postinst
#!/bin/sh
[ -z "$${IPKG_INSTROOT}" ] || exit 0
[ -x /etc/init.d/wifirepeater ] || exit 0
/etc/init.d/wifirepeater enable
/etc/init.d/wifirepeater start
exit 0
endef

define Package/luci-app-wifirepeater
  PKGARCH:=all
  SECTION:=luci
  CATEGORY:=LuCI
  SUBMENU:=3. Applications
  TITLE:=LuCI page for the WiFi Repeater with node failover
  DEPENDS:=+luci-base +wifirepeater
endef

define Package/luci-app-wifirepeater/description
  LuCI page for wifirepeater. Select the WiFi adapter to use for the uplink,
  configure multiple upstream nodes, and view the current node, signal and
  failover state. AP settings are managed separately in OpenWrt's wireless
  page. The page is available under Network -> WiFi Repeater.
endef

define Package/luci-app-wifirepeater/install
	$(INSTALL_DIR) $(1)/usr/share/luci/menu.d $(1)/usr/share/rpcd/acl.d
	$(INSTALL_DIR) $(1)/www/luci-static/resources/view/wifirepeater
	$(INSTALL_DATA) ./files/usr/share/luci/menu.d/luci-app-wifirepeater.json $(1)/usr/share/luci/menu.d/
	$(INSTALL_DATA) ./files/usr/share/rpcd/acl.d/luci-app-wifirepeater.json $(1)/usr/share/rpcd/acl.d/
	$(INSTALL_DATA) ./files/www/luci-static/resources/view/wifirepeater/overview_v172.js $(1)/www/luci-static/resources/view/wifirepeater/overview_v172.js
endef

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
endef

define Build/Configure
endef

define Build/Compile
endef

$(eval $(call BuildPackage,wifirepeater))
$(eval $(call BuildPackage,luci-app-wifirepeater))
