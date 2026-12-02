//
//  kern_amfipresence.hpp
//  AMFIPresence
//
//  Restores the parts of AppleMobileFileIntegrity's configuration that
//  Transparency, Consent and Control (TCC) relies on when SIP's kext-signing
//  bit is disabled (i.e. on a hackintosh).
//

#ifndef kern_amfipresence_hpp
#define kern_amfipresence_hpp

#include <Headers/kern_api.hpp>

class AMFIPresencePlugin {
public:
	/**
	 *  Register the AMFI kext load callback.
	 */
	void init();

	/**
	 *  Patch AppleMobileFileIntegrity once Lilu hands it to us.
	 */
	void processKext(KernelPatcher &patcher, size_t index, mach_vm_address_t address, size_t size);
};

#endif /* kern_amfipresence_hpp */
