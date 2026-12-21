# FreePascalOS
# Copyright (C) 2026 Brandon Scott
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.

# Free Pascal's packages for FreePascalOS: the FCL and the RTL's other
# packages that the Lazarus IDE, its packages and lazbuild use, compiled
# from the 3.2.2 sources with the FreePascalOS platform layers and
# patches in toolchain/fpc/packages (prepare-packages.sh makes the
# patched copy). Included by toolchain/fpc/fpc.mk.
#
# Each package is compiled into the native compiler's unit tree,
# /usr/lib/fpc/3.2.2/units/<cpu>-freepascalos/<package> (ordinary units,
# linked into the programs that use them), where /etc/fpc.cfg finds them
# on the system, and where the host's cross builds (the ports'
# fpc_packages, the Lazarus port) find them as well.
#
# For each package NAME:
#   FPC_PACKAGE_REQUIRES_NAME   the packages it uses
#   FPC_PACKAGE_PATHS_NAME      its folders (unit and include paths, in
#                               order: the FreePascalOS layer first)
#   FPC_PACKAGE_INCLUDES_NAME   folders of include files only
#   FPC_PACKAGE_OPTIONS_NAME    compiler options of its own (its fpmake's)
#   FPC_PACKAGE_UNITS_NAME      the units compiled (each compiles the
#                               units of the package it uses; one
#                               already compiled that way is not
#                               compiled again)
# all relative to the package's folder.
#
# Packages and units of upstream's left out here: those for other
# systems' interfaces (winunits, x11, gtk, ...), C library bindings
# (fcl-db's connections, openssl, iconvenc, libc), fcl-async (Linux's
# epoll and the BSDs' kqueue; nothing here uses it), the web servers'
# module glue (Apache, FastCGI, http.sys, libmicrohttpd), rtl-extra's ipc
# (System V IPC) and printer (no printing yet), and fpindexer (the IDE's
# help reads CHM files without it).

FPC_PACKAGE_NAMES := rtl-objpas rtl-extra rtl-console rtl-generics rtl-unicode hash paszlib pasjpeg libtar tplylib regexpr \
	fcl-base fcl-xml fcl-json fcl-image fcl-res fcl-registry fcl-extra fcl-passrc fcl-js fcl-process \
	fcl-net fcl-db fcl-web fcl-fpcunit chm fpmkunit fppkg

FPC_PACKAGE_SOURCE_COPY := $(NATIVE_FPC_BUILD_DIRECTORY)/package-source
FPC_PACKAGE_SOURCE_STAMP := $(FPC_PACKAGE_SOURCE_COPY)/.prepared
FPC_PACKAGE_OVERLAY_FILES := $(shell find toolchain/fpc/packages -type f -not -name packages.mk 2>/dev/null)

# rtl-extra: sockets (BSD sockets on the system's network and local
# sockets), serial (Sys.SerialPorts), and the portable units.
FPC_PACKAGE_REQUIRES_rtl-extra :=
FPC_PACKAGE_PATHS_rtl-extra := src/freepascalos src/inc
FPC_PACKAGE_UNITS_rtl-extra := src/freepascalos/sockets.pp src/freepascalos/serial.pp src/inc/ucomplex.pp \
	src/inc/objects.pp src/inc/matrix.pp src/inc/real48utils.pp

# rtl-console: crt, keyboard, video and mouse on the system's terminals
# (ANSI escape sequences; unix/convert.inc's code page tables).
FPC_PACKAGE_REQUIRES_rtl-console := rtl-extra
FPC_PACKAGE_PATHS_rtl-console := src/freepascalos src/inc
FPC_PACKAGE_INCLUDES_rtl-console := src/unix
FPC_PACKAGE_UNITS_rtl-console := src/freepascalos/terminalio.pp src/freepascalos/keyboard.pp src/freepascalos/mouse.pp src/freepascalos/video.pp \
	src/freepascalos/crt.pp

# rtl-objpas: the units the runtime library does not have already
# (compiled without the package's folder as a unit path, so the runtime
# library's own strutils, variants, ... are used).
FPC_PACKAGE_REQUIRES_rtl-objpas :=
FPC_PACKAGE_PATHS_rtl-objpas :=
FPC_PACKAGE_INCLUDES_rtl-objpas := src/inc
FPC_PACKAGE_UNITS_rtl-objpas := src/inc/fmtbcd.pp src/inc/stdconvs.pp src/inc/widestrutils.pp src/inc/nullable.pp \
	src/inc/rtti.pp

FPC_PACKAGE_REQUIRES_rtl-generics :=
FPC_PACKAGE_PATHS_rtl-generics := src src/inc
FPC_PACKAGE_UNITS_rtl-generics := src/generics.collections.pas src/generics.defaults.pas src/generics.hashes.pas \
	src/generics.helpers.pas src/generics.memoryexpanders.pas src/generics.strings.pas

# rtl-unicode: the bidirectional text units (character, unicodedata and
# the code pages are in the runtime library already).
FPC_PACKAGE_REQUIRES_rtl-unicode :=
FPC_PACKAGE_PATHS_rtl-unicode := src/inc
FPC_PACKAGE_UNITS_rtl-unicode := src/inc/freebidi.pp src/inc/utf8bidi.pp

FPC_PACKAGE_REQUIRES_hash :=
FPC_PACKAGE_PATHS_hash := src
FPC_PACKAGE_UNITS_hash := src/md5.pp src/sha1.pp src/crc.pas src/ntlm.pas src/uuid.pas src/hmac.pp src/unixcrypt.pas

FPC_PACKAGE_REQUIRES_paszlib := hash
FPC_PACKAGE_PATHS_paszlib := src
FPC_PACKAGE_UNITS_paszlib := src/paszlib.pas src/zip.pas src/unzip.pas src/zipper.pp src/zstream.pp

FPC_PACKAGE_REQUIRES_pasjpeg :=
FPC_PACKAGE_PATHS_pasjpeg := src
FPC_PACKAGE_UNITS_pasjpeg := src/buildpasjpeg.pp

FPC_PACKAGE_REQUIRES_libtar :=
FPC_PACKAGE_PATHS_libtar := src
FPC_PACKAGE_UNITS_libtar := src/libtar.pp

FPC_PACKAGE_REQUIRES_tplylib :=
FPC_PACKAGE_PATHS_tplylib := src
FPC_PACKAGE_OPTIONS_tplylib := -Sg
FPC_PACKAGE_UNITS_tplylib := src/lexlib.pas src/yacclib.pas

FPC_PACKAGE_REQUIRES_regexpr :=
FPC_PACKAGE_PATHS_regexpr := src
FPC_PACKAGE_UNITS_regexpr := src/regexpr.pas src/uregexpr.pp src/oldregexpr.pp src/regex.pp

# fcl-base in full (contnrs and syncobjs are in the runtime library).
FPC_PACKAGE_REQUIRES_fcl-base :=
FPC_PACKAGE_PATHS_fcl-base := src/freepascalos src
FPC_PACKAGE_UNITS_fcl-base := $(addprefix src/,ascii85.pp avl_tree.pp base64.pp pascodegen.pp fpobserver.pp \
	blowfish.pp bufstream.pp cachecls.pp singleinstance.pp custapp.pp eventlog.pp fptimer.pp gettext.pp idea.pp \
	inicol.pp inifiles.pp iostream.pp nullstream.pp maskutils.pp pooledmm.pp rtfpars.pp rttiutils.pp \
	streamcoll.pp streamex.pp streamio.pp fptemplate.pp uriparser.pp wformat.pp whtml.pp wtex.pp \
	fpexprpars.pp csvreadwrite.pp csvdocument.pp advancedipc.pp advancedsingleinstance.pas) \
	$(if $(wildcard $(FPC_PACKAGE_SOURCE)/fcl-base/src/basenenc.pp),src/basenenc.pp)
# basenenc (base-N encodings, FPC 3.2.4 on; fcl-web's fpjwt uses it).

FPC_PACKAGE_REQUIRES_fcl-xml := fcl-base
FPC_PACKAGE_PATHS_fcl-xml := src
FPC_PACKAGE_OPTIONS_fcl-xml := -S2h
FPC_PACKAGE_UNITS_fcl-xml := $(addprefix src/,dom.pp xmlutils.pp dtdmodel.pp xmlreader.pp xmltextreader.pp \
	xmlread.pp xmlwrite.pp xmlcfg.pp xmlconf.pp xmlstreaming.pp xpath.pp sax.pp sax_xml.pp htmldefs.pp \
	htmlelements.pp htmlwriter.pp htmwrite.pp dom_html.pp sax_html.pp xhtml.pp)

FPC_PACKAGE_REQUIRES_fcl-json := fcl-base
FPC_PACKAGE_PATHS_fcl-json := src
FPC_PACKAGE_UNITS_fcl-json := $(addprefix src/,fpjson.pp jsonscanner.pp jsonparser.pp jsonreader.pp jsonconf.pp \
	fpjsonrtti.pp fpjsontopas.pp jsonini.pp json2yaml.pp)

# fcl-image without FreeType (ftfont: a C library) and its X window dumps.
FPC_PACKAGE_REQUIRES_fcl-image := fcl-base paszlib pasjpeg
FPC_PACKAGE_PATHS_fcl-image := src
FPC_PACKAGE_UNITS_fcl-image := $(addprefix src/,fpimage.pp fpimgcmn.pp fpcanvas.pp fpimgcanv.pp fppixlcanv.pp \
	pixtools.pp ellipses.pp clipping.pp extinterpolation.pp fpcolhash.pas fpditherer.pas fpquantizer.pas \
	bmpcomn.pp fpreadbmp.pp fpwritebmp.pp pngcomn.pp fpreadpng.pp fpwritepng.pp fpreadjpeg.pas fpwritejpeg.pas \
	pcxcomn.pas fpreadpcx.pas fpwritepcx.pas fpreadpnm.pp fpwritepnm.pp targacmn.pp fpreadtga.pp fpwritetga.pp \
	fptiffcmn.pas fpreadtiff.pas fpwritetiff.pas fpreadxpm.pp fpwritexpm.pp fpreadgif.pas fpreadpsd.pas \
	xwdfile.pp fpreadxwd.pas fpbarcode.pp fpimgbarcode.pp fpimggauss.pp fpqrcodegen.pp fpimgqrcode.pp)

FPC_PACKAGE_REQUIRES_fcl-res := fcl-base tplylib
FPC_PACKAGE_PATHS_fcl-res := src
FPC_PACKAGE_UNITS_fcl-res := $(addprefix src/,resource.pp resourcetree.pp resfactory.pp resdatastream.pp \
	resmerger.pp reswriter.pp resreader.pp acceleratorsresource.pp bitmapresource.pp groupresource.pp \
	groupiconresource.pp groupcursorresource.pp icocurtypes.pp stringtableresource.pp versionresource.pp \
	versionconsts.pp versiontypes.pp coffreader.pp coffwriter.pp xcoffwriter.pp elfreader.pp elfwriter.pp \
	externalreader.pp externalwriter.pp machoreader.pp machowriter.pp dfmreader.pp tlbreader.pp \
	winpeimagereader.pp rcparser.pas rcreader.pp)

# fcl-registry: TRegistry kept in an XML file (xmlreg), as on every
# system but Windows.
FPC_PACKAGE_REQUIRES_fcl-registry := fcl-base fcl-xml
FPC_PACKAGE_PATHS_fcl-registry := src
FPC_PACKAGE_UNITS_fcl-registry := src/xmlreg.pp src/registry.pp

# fcl-extra: daemons as the system's services, and version information.
FPC_PACKAGE_REQUIRES_fcl-extra := fcl-base fcl-res
FPC_PACKAGE_PATHS_fcl-extra := src/freepascalos src
FPC_PACKAGE_UNITS_fcl-extra := src/daemonapp.pp src/fileinfo.pp

FPC_PACKAGE_REQUIRES_fcl-passrc := fcl-base
FPC_PACKAGE_PATHS_fcl-passrc := src
FPC_PACKAGE_UNITS_fcl-passrc := $(addprefix src/,pastree.pp pscanner.pp pparser.pp pasresolver.pp \
	pasresolveeval.pas pastounittest.pp passrcutil.pp paswrite.pp pasuseanalyzer.pas)

FPC_PACKAGE_REQUIRES_fcl-js := fcl-base fcl-json
FPC_PACKAGE_PATHS_fcl-js := src
FPC_PACKAGE_UNITS_fcl-js := $(addprefix src/,jsbase.pp jstoken.pp jstree.pp jssrcmap.pas jsscanner.pp jsparser.pp \
	jswriter.pp jsminifier.pp)

# fcl-process: TProcess and pipes on the kernel's processes, simpleipc
# on local sockets, and the debug message units over it.
FPC_PACKAGE_REQUIRES_fcl-process := fcl-base
FPC_PACKAGE_PATHS_fcl-process := src/freepascalos src
FPC_PACKAGE_OPTIONS_fcl-process := -S2h
FPC_PACKAGE_UNITS_fcl-process := src/pipes.pp src/process.pp src/simpleipc.pp src/dbugmsg.pp src/dbugintf.pp

# fcl-net: TSocketStream and friends on rtl-extra's sockets, host names
# through the system's resolver.
FPC_PACKAGE_REQUIRES_fcl-net := fcl-base fcl-xml fcl-passrc rtl-extra
FPC_PACKAGE_PATHS_fcl-net := src/freepascalos src
FPC_PACKAGE_UNITS_fcl-net := src/freepascalos/socketwaits.pp src/resolve.pp src/sslbase.pp src/ssockets.pp src/sslsockets.pp

# fcl-db's base: datasets (the LCL's data controls use them), the
# in-memory, CSV, SDF and JSON ones, the SQL parser and sqldb's framework
# without the client libraries' connections. TDbf (dBase files) is left
# out: its file locking is written for Unix and Windows.
FPC_PACKAGE_REQUIRES_fcl-db := rtl-objpas fcl-base fcl-xml fcl-json
FPC_PACKAGE_PATHS_fcl-db := src/base src/dbase src/memds src/sdf src/json src/sql src/sqldb src/export
FPC_PACKAGE_OPTIONS_fcl-db := -S2h
FPC_PACKAGE_UNITS_fcl-db := $(addprefix src/base/,db.pas dbconst.pas sqltypes.pp bufdataset.pas \
	bufdataset_parser.pp csvdataset.pp dbcoll.pp sqlscript.pp fieldmap.pp dbwhtml.pp xmldatapacketreader.pp) \
	src/memds/memds.pp src/sdf/sdfdata.pp src/json/fpjsondataset.pp src/json/extjsdataset.pp \
	src/sql/fpsqltree.pp src/sql/fpsqlscanner.pp src/sql/fpsqlparser.pas src/sqldb/sqldb.pp src/sqldb/sqldblib.pp

# fcl-web's base: HTTP definitions, the HTTP client and server, routes,
# sessions and the web module framework (no server module glue).
FPC_PACKAGE_REQUIRES_fcl-web := fcl-base fcl-xml fcl-json fcl-net fcl-db fcl-process hash
# FPC 3.2.4 moved the JWT and OAuth2 units from src/base to src/jwt.
FPC_WEB_JWT_DIRECTORY := $(if $(wildcard $(FPC_PACKAGE_SOURCE)/fcl-web/src/jwt/fpjwt.pp),src/jwt,src/base)
FPC_PACKAGE_PATHS_fcl-web := src/base src/jsonrpc src/webdata $(filter-out src/base,$(FPC_WEB_JWT_DIRECTORY))
FPC_PACKAGE_UNITS_fcl-web := $(addprefix src/base/,httpdefs.pp httpprotocol.pp httproute.pp fphttpstatus.pas \
	fphttp.pp websession.pp iniwebsession.pp webutil.pp custweb.pp fpweb.pp webpage.pp fphtml.pp \
	cgiprotocol.pp custcgi.pp fpcgi.pp fphttpclient.pp fphttpserver.pp custhttpapp.pp fphttpapp.pp \
	fpwebfile.pp fpwebproxy.pp fpwebclient.pp fphttpwebclient.pp \
	fpmimetypes.pp restbase.pp) $(addprefix $(FPC_WEB_JWT_DIRECTORY)/,fpjwt.pp fpoauth2.pp fpoauth2ini.pp) \
	src/jsonrpc/fpjsonrpc.pp src/jsonrpc/webjsonrpc.pp

FPC_PACKAGE_REQUIRES_fcl-fpcunit := fcl-base fcl-xml paszlib libtar
FPC_PACKAGE_PATHS_fcl-fpcunit := src
FPC_PACKAGE_UNITS_fcl-fpcunit := $(addprefix src/,fpcunit.pp testregistry.pp testutils.pp testdecorator.pp \
	fpcunitreport.pp plaintestreport.pp xmltestreport.pp digesttestreport.pp latextestreport.pp \
	testreport.pp ubmockobject.pp xmlreporter.pas consoletestrunner.pas simpletestrunner.pas)

FPC_PACKAGE_REQUIRES_chm := fcl-base fcl-xml rtl-generics
FPC_PACKAGE_PATHS_chm := src
FPC_PACKAGE_UNITS_chm := $(addprefix src/,chmbase.pas chmtypes.pas chmreader.pas chmwriter.pas chmfilewriter.pas \
	chmsitemap.pas chmspecialfiles.pas htmlindexer.pas fasthtmlparser.pas htmlutil.pas paslzx.pas \
	paslzxcomp.pas paslznonslide.pas chmfiftimain.pas lzxcompressthread.pas itolitlstypes.pas \
	itsftransform.pas itolitlsreader.pas)

# fpmkunit (fpmake's unit, knowing the system as a target) and fppkg's
# units (the Lazarus IDE's package configuration uses them).
FPC_PACKAGE_REQUIRES_fpmkunit := fcl-process paszlib libtar
FPC_PACKAGE_PATHS_fpmkunit := src
FPC_PACKAGE_UNITS_fpmkunit := src/fpmkunit.pp

FPC_PACKAGE_REQUIRES_fppkg := fpmkunit fcl-xml fcl-web fcl-net paszlib
FPC_PACKAGE_PATHS_fppkg := src
FPC_PACKAGE_UNITS_fppkg := $(addprefix src/,fprepos.pp fpxmlrep.pp pkgrepos.pp pkgmessages.pp pkgoptions.pp \
	pkgglobals.pp pkghandler.pp pkgmkconv.pp pkgdownload.pp pkgfpmake.pp pkgcommands.pp \
	pkgpackagesstructure.pp pkguninstalledsrcsrepo.pp pkgfppkg.pp pkgfphttp.pp)

# --- Rules -------------------------------------------------------------------

FPC_PACKAGE_STAMPS := $(foreach package,$(FPC_PACKAGE_NAMES),$(NATIVE_FPC_UNIT_ROOT)/$(package)/.built)

# Free Pascal's sources: without the checked build's checks (see
# NATIVE_COMPILER_FLAGS).
FPC_PACKAGE_FLAGS := $(filter-out $(RUNTIME_CHECK_FLAGS),$(USER_FLAGS)) -vw-n- -Fu$(RTL_USER_DIRECTORY) -Fu$(SYSTEM_LIBRARY_OBJECTS)

.PHONY: fpc-packages fpc-package-source
fpc-packages: $(FPC_PACKAGE_STAMPS)
fpc-package-source: $(FPC_PACKAGE_SOURCE_STAMP)

$(FPC_PACKAGE_SOURCE_STAMP): toolchain/fpc/prepare-packages.sh $(FPC_PACKAGE_OVERLAY_FILES) toolchain/fpc/packages/packages.mk
	FPC_SOURCE=$(FPC_SOURCE) toolchain/fpc/prepare-packages.sh $(FPC_PACKAGE_SOURCE_COPY) $(FPC_PACKAGE_NAMES)
	@touch $@

# Compiles package $(1): every unit of its list, into its folder of the
# unit tree, with the units of the packages it uses.
define build-fpc-package
$(NATIVE_FPC_UNIT_ROOT)/$(1)/.built: $(FPC_PACKAGE_SOURCE_STAMP) $(NATIVE_FPC_UNITS_STAMP) \
		$(foreach package,$(FPC_PACKAGE_REQUIRES_$(1)),$(NATIVE_FPC_UNIT_ROOT)/$(package)/.built)
	@rm -rf $(NATIVE_FPC_UNIT_ROOT)/$(1)
	@mkdir -p $(NATIVE_FPC_UNIT_ROOT)/$(1)
	@set -e; for unit in $(FPC_PACKAGE_UNITS_$(1)); do \
		ppu=$$$$(basename $$$$unit | sed 's/\.[a-z]*$$$$//' | tr A-Z a-z).ppu; \
		if [ -f $(NATIVE_FPC_UNIT_ROOT)/$(1)/$$$$ppu ]; then continue; fi; \
		echo "fpc $(1): $$$$unit"; \
		$(TARGET_FPC) $(FPC_PACKAGE_FLAGS) $(FPC_PACKAGE_OPTIONS_$(1)) \
			$(foreach package,$(call fpc-package-closure,$(1)),-Fu$(NATIVE_FPC_UNIT_ROOT)/$(package)) \
			$(foreach path,$(FPC_PACKAGE_PATHS_$(1)),-Fu$(FPC_PACKAGE_SOURCE_COPY)/$(1)/$(path) \
				-Fi$(FPC_PACKAGE_SOURCE_COPY)/$(1)/$(path)) \
			$(foreach path,$(FPC_PACKAGE_INCLUDES_$(1)),-Fi$(FPC_PACKAGE_SOURCE_COPY)/$(1)/$(path)) \
			-FU$(NATIVE_FPC_UNIT_ROOT)/$(1) $(FPC_PACKAGE_SOURCE_COPY)/$(1)/$$$$unit > $(NATIVE_FPC_UNIT_ROOT)/$(1)/.log 2>&1 || \
			{ cat $(NATIVE_FPC_UNIT_ROOT)/$(1)/.log; exit 1; }; \
	done
	@rm -f $(NATIVE_FPC_UNIT_ROOT)/$(1)/.log
	@touch $$@

endef

# The packages $(1) uses, directly or through others.
fpc-package-closure = $(sort $(foreach package,$(FPC_PACKAGE_REQUIRES_$(1)),$(package) $(call fpc-package-closure,$(package))))

$(foreach package,$(FPC_PACKAGE_NAMES),$(eval $(call build-fpc-package,$(package))))
