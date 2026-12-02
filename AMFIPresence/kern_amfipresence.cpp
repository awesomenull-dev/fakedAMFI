//
//  kern_amfipresence.cpp
//  AMFIPresence
//
//  Why this kext exists
//  --------------------
//  AppleMobileFileIntegrity starts with TCC entitlement hardening enabled:
//
//      static int tccEntitlementHardening = 1;
//      void configurationSettingsInit() {
//          if (!csr_check(CSR_ALLOW_UNSIGNED_KEXTS) || BootedDevice)
//              tccEntitlementHardening = 0;
//          ...
//      }
//
//  On a hackintosh the kext-signing bit is cleared, so AMFI disables its TCC
//  entitlement hardening.  tccd still asks AMFI for the requesting process's
//  TCC entitlements and for the hardening verdict; when hardening is off that
//  path no longer returns what TCC expects, and the "allow camera / microphone"
//  prompts silently never appear.  AMFI itself is perfectly present, it just
//  reports that it is not enforcing the TCC part.
//
//  This plugin hooks ConfigurationSettings::enforceTCCEntitlementHardening()
//  inside com.apple.driver.AppleMobileFileIntegrity and reports the hardening
//  as present again, i.e. it makes AMFI look to TCC exactly like it does on a
//  real Mac.  Signature enforcement is deliberately left untouched: kexts and
//  binaries accepted because of amfi=0x80 stay accepted.
//
//  It only does anything in the configuration it exists for: both
//  amfi=0x80 and amfi_get_out_of_my_way=0x1 must be on the command line.
//  Without those AMFI is either fully enforcing or was booted differently,
//  and the plugin stays out of the way entirely.
//

#include <Headers/kern_api.hpp>
#include <Headers/kern_util.hpp>
#include <Headers/plugin_start.hpp>

#include "kern_amfipresence.hpp"

static const char *bootargOff[] {
	"-amfipresenceoff"
};

static const char *bootargDebug[] {
	"-amfipresencedbg"
};

static const char *bootargBeta[] {
	"-amfipresencebeta"
};

enum PluginMode : uint32_t {
	/// Restore AMFI's TCC entitlement hardening (the reason this kext exists).
	ModeTCC    = 1U << 0,
	/// Also restore iCloud entitlement hardening, which is disabled by the same
	/// SIP check and breaks iCloud services on some setups. Off by default
	/// because it makes AMFI stricter than stock macOS for unentitled apps.
	ModeICloud = 1U << 1,
	/// Do not override anything, only log what AMFI reports.
	ModeReport = 1U << 2,
};

static uint32_t pluginMode = ModeTCC;

/// The single setup this plugin is written for; anything else is left alone.
static constexpr int requiredAMFIMask   = 0x80;
static constexpr int requiredOutOfMyWay = 0x1;

static const char *pathAMFI[] {
	"/System/Library/Extensions/AppleMobileFileIntegrity.kext/Contents/MacOS/AppleMobileFileIntegrity"
};

static KernelPatcher::KextInfo kextAMFI {
	"com.apple.driver.AppleMobileFileIntegrity",
	pathAMFI,
	arrsize(pathAMFI),
	{true}, // already loaded: process it as soon as Lilu is up
	{},
	KernelPatcher::KextInfo::Unloaded
};

/// Private C++ singleton inside AppleMobileFileIntegrity.kext. We only ever
/// pass its pointer back to the original implementation.
struct ConfigurationSettings;

static bool (*orgEnforceTccHardening)(ConfigurationSettings *) {nullptr};
static bool (*orgEnforceICloudHardening)(ConfigurationSettings *) {nullptr};

static bool wrapEnforceTccHardening(ConfigurationSettings *self) {
	bool current = orgEnforceTccHardening != nullptr ? orgEnforceTccHardening(self) : false;

	if (pluginMode & ModeReport) {
		SYSLOG("amfipresence", "AMFI reports TCC entitlement hardening = %d (report only)", current);
		return current;
	}

	if (!current)
		DBGLOG("amfipresence", "forcing AMFI TCC entitlement hardening on");

	return true;
}

static bool wrapEnforceICloudHardening(ConfigurationSettings *self) {
	bool current = orgEnforceICloudHardening != nullptr ? orgEnforceICloudHardening(self) : false;

	if (pluginMode & ModeReport) {
		SYSLOG("amfipresence", "AMFI reports iCloud entitlement hardening = %d (report only)", current);
		return current;
	}

	if (!current)
		DBGLOG("amfipresence", "forcing AMFI iCloud entitlement hardening on");

	return true;
}

/**
 *  Check that the machine was booted with AMFI's signature work out of the
 *  way, which is the only configuration this plugin is meant for. The verdict
 *  is always logged so an inactive plugin is visible in the boot log.
 */
static bool amfiBypassRequested() {
	int amfiMask = 0;
	int outOfMyWay = 0;

	bool hasMask = PE_parse_boot_argn("amfi", &amfiMask, sizeof(amfiMask));
	bool hasOutOfMyWay = PE_parse_boot_argn("amfi_get_out_of_my_way", &outOfMyWay, sizeof(outOfMyWay));

	if (hasMask && amfiMask == requiredAMFIMask && hasOutOfMyWay && outOfMyWay == requiredOutOfMyWay) {
		SYSLOG("amfipresence", "AMFI bypass is active (amfi=0x%x get_out_of_my_way=0x%x), restoring its TCC configuration",
			   static_cast<unsigned>(amfiMask), static_cast<unsigned>(outOfMyWay));
		return true;
	}

	SYSLOG("amfipresence", "needs amfi=0x%x and amfi_get_out_of_my_way=0x%x (got %s0x%x and %s0x%x), leaving AMFI untouched",
		   static_cast<unsigned>(requiredAMFIMask), static_cast<unsigned>(requiredOutOfMyWay),
		   hasMask ? "" : "unset/", static_cast<unsigned>(hasMask ? amfiMask : 0),
		   hasOutOfMyWay ? "" : "unset/", static_cast<unsigned>(hasOutOfMyWay ? outOfMyWay : 0));
	return false;
}

void AMFIPresencePlugin::init() {
	if (!amfiBypassRequested())
		return;

	uint32_t requestedMode = 0;
	if (PE_parse_boot_argn("amfipresence", &requestedMode, sizeof(requestedMode)))
		pluginMode = requestedMode;

	if ((pluginMode & (ModeTCC | ModeICloud | ModeReport)) == 0) {
		SYSLOG("amfipresence", "invalid amfipresence=%u, falling back to TCC only", pluginMode);
		pluginMode = ModeTCC;
	}

	SYSLOG("amfipresence", "starting with mode 0x%x", pluginMode);

	lilu.onKextLoadForce(&kextAMFI, 1,
		[](void *user, KernelPatcher &patcher, size_t index, mach_vm_address_t address, size_t size) {
			static_cast<AMFIPresencePlugin *>(user)->processKext(patcher, index, address, size);
		}, this);
}

void AMFIPresencePlugin::processKext(KernelPatcher &patcher, size_t index, mach_vm_address_t address, size_t size) {
	if (kextAMFI.loadIndex != index)
		return;

	// Report the raw configuration variable when its local symbol survived
	// stripping. Useful when the hook below cannot be installed.
	auto hardeningVar = patcher.solveSymbol(index, "__ZL23tccEntitlementHardening", address, size);
	if (hardeningVar != 0)
		SYSLOG("amfipresence", "tccEntitlementHardening is at %p and currently %d",
			   reinterpret_cast<void *>(hardeningVar), *reinterpret_cast<int *>(hardeningVar));
	else
		DBGLOG("amfipresence", "tccEntitlementHardening symbol is not available, relying on the hook");

	patcher.clearError();

	bool routed = false;

	if (pluginMode & ModeICloud) {
		KernelPatcher::RouteRequest requests[] {
			{"__ZN21ConfigurationSettings30enforceTCCEntitlementHardeningEv",
			 wrapEnforceTccHardening, orgEnforceTccHardening},
			{"__ZN21ConfigurationSettings33enforceICloudEntitlementHardeningEv",
			 wrapEnforceICloudHardening, orgEnforceICloudHardening},
		};

		routed = patcher.routeMultiple(index, requests, arrsize(requests), address, size);
	} else {
		KernelPatcher::RouteRequest request {
			"__ZN21ConfigurationSettings30enforceTCCEntitlementHardeningEv",
			wrapEnforceTccHardening, orgEnforceTccHardening};

		routed = patcher.routeMultiple(index, &request, 1, address, size);
	}

	if (!routed) {
		SYSLOG("amfipresence", "failed to hook AMFI configuration settings (%d)", patcher.getError());
		patcher.clearError();
		return;
	}

	SYSLOG("amfipresence", "AMFI TCC entitlement hardening is now reported as present");
	if (pluginMode & ModeICloud)
		SYSLOG("amfipresence", "AMFI iCloud entitlement hardening is now reported as present");
}

static AMFIPresencePlugin amfiPresence;

PluginConfiguration ADDPR(config) {
	xStringify(PRODUCT_NAME),
	parseModuleVersion(xStringify(MODULE_VERSION)),
	LiluAPI::AllowNormal | LiluAPI::AllowInstallerRecovery,
	bootargOff,
	arrsize(bootargOff),
	bootargDebug,
	arrsize(bootargDebug),
	bootargBeta,
	arrsize(bootargBeta),
	KernelVersion::Mojave,
	KernelVersion::Tahoe,
	[]() {
		amfiPresence.init();
	}
};
