// DPI side of sim/hdmi_tb.sv: decodes the 576p TMDS stream like a TV.
#include "hdmi_decode.h"
static Hdmi hdmi;
extern "C" void hdmi_tick(int q0, int q1, int q2, int rgb, int de, int vs)
{
	hdmi.tick(q0, q1, q2, (uint32_t)rgb & 0xFFFFFF, de, vs);
}
// checks start here (after a change of mode at the start of a test)
extern "C" void hdmi_mark()
{
	hdmi.bad_structure = 0; hdmi.bad_ecc = 0; hdmi.video_mismatch = 0; hdmi.left.clear();
}
extern "C" int hdmi_report(int lo_cts, int hi_cts)
{
	int n = (int)hdmi.left.size(), bad = 0;
	for (int i = 1; i < n; i++) if ((int16_t)(hdmi.left[i] - hdmi.left[i-1]) != 1000) bad++;
	printf("[hdmi] %llu packets, ECC errors %llu, structure errors %llu; ACR %llu (N=%u CTS=%u), audio packets %llu, AVI %llu, audio IF %llu, SPD %llu\n",
	       (unsigned long long)hdmi.packets, (unsigned long long)hdmi.bad_ecc, (unsigned long long)hdmi.bad_structure,
	       (unsigned long long)hdmi.types[1], hdmi.acr_n, hdmi.acr_cts, (unsigned long long)hdmi.types[2],
	       (unsigned long long)hdmi.types[0x82], (unsigned long long)hdmi.types[0x84], (unsigned long long)hdmi.types[0x83]);
	printf("[hdmi] mm %llu..%llu\n", (unsigned long long)hdmi.first_mm, (unsigned long long)hdmi.last_mm); printf("[hdmi] %d audio samples, %d steps off the sawtooth; video %llu pixels, %llu mismatches\n",
	       n, bad, (unsigned long long)hdmi.video_pixels, (unsigned long long)hdmi.video_mismatch);
	return hdmi.bad_ecc == 0 && hdmi.bad_structure == 0 && hdmi.acr_n == 6144 &&
	       (int)hdmi.acr_cts >= lo_cts && (int)hdmi.acr_cts <= hi_cts && n > 1000 && bad <= n / 200 &&
	       hdmi.types[0x82] > 0 && hdmi.types[0x84] > 0 && hdmi.video_mismatch == 0;
}
