"""The night film's clock: 24 fps, 140 BPM, 64 beats = 16 bars = 27.4 s, 658 frames. Film frames are 1-based. Everything that happens has its beat here."""
FPS, BPM, BEATS = 24, 140, 64
def beat(b): return b * 60 / BPM                              # seconds
def frame(b): return 1 + b * 60 / BPM * FPS                   # film frame, float
def hit(b): return round(frame(b))                            # first film frame that shows a beat as landed
def at(f): return (f - 1) / FPS                               # seconds at film frame f
def beats(f): return at(f) * BPM / 60                         # beats at film frame f
FRAMES = hit(BEATS) - 1
CUTS = {"vigil": 0, "boot": 6, "reel": 18, "okra": 26, "bird": 36, "cash": 44, "end": 52}      # beat of every cut
SHOTS = {n: (hit(b), hit(e) - 1) for (n, b), e in zip(CUTS.items(), [*list(CUTS.values())[1:], BEATS])}
LOCK = 57                                                     # the money snaps into the mark
LINK = 57                                                     # and with it the last window, the address, snaps open
POPS = {"boot": [11, 12, 13, 14],                               # beats on which a window snaps open, in the order of the shot's window list
        "reel": [16, 16.5, 17, 17.5, 18, 18.5, 19, 19.5, 20],
        "okra": [26, 27, 27.5, 28.5, 31.5],
        "bird": [36, 36.5, 37, 37.5, 38, 38.5],
        "cash": [45, 46, 47, 48, 49, 50.5]}
BALANCE = [(44, 12480), (45, 14920), (46, 48047), (47, 131902), (48, 262740), (49, 402621), (50.5, 1048576)]    # dollars that stand on the phone from this beat on
BANK = [(16, 860, "Nightreel"), (18, 1240, "Nightreel"), (20, 1980, "Nightreel"), (21, 2720, "Nightreel"), (22, 3460, "Nightreel"), (23, 4100, "Nightreel"), (24, 4730, "Nightreel"), (25, 5390, "Nightreel"),
        (26.5, 5870, "Okra Club"), (28.5, 6510, "Okra Club"), (30, 7430, "Okra Club"), (31.5, 8310, "Okra Club"), (32, 8960, "Okra Club"), (33, 9840, "Okra Club"), (34, 10730, "Okra Club"), (35, 11600, "Okra Club")]     # the same account on the old monitor, before the money shot
PRINT = [45, 45.5, 46, 46.5] + [47 + k / 4 for k in range(14)] + [50.5 + k / 6 for k in range(7)]      # beats on which the phone lets go of a big banknote: halves, quarters, sixths
# the doves of the third company. Four small ones leave from answers that have been read; one large one unfolds from an answer, crosses his armour, hangs there in the light of the laptop and then takes us along
#          beat, window, bird, mirrored, way (after the window), size at the end, frames in the air
FLIGHTS = [(38.25, 0, 0, 0, (20, 520), (-330, 330), 1.25, 26), (39.5, 2, 0, 0, (0, 760), (-400, 720), 1.4, 26), (40.5, 3, 2, 0, (1085, 730), (1480, 560), 1.4, 26), (42, 5, 2, 0, (1075, 1030), (1560, 1330), 1.9, 24)]
HERO = 39.2                                                   # beat on which the large one comes out of window 4
LAST = [(404, 252, 962, .10), (407, 268, 972, .21), (412, 318, 1010, .43), (418, 402, 1072, .68), (425, 492, 1120, .88), (433, 548, 1140, .98), (441, 566, 1156, 1.06), (446, 562, 1178, 1.24), (449, 552, 1196, 1.60), (451, 544, 1206, 2.05), (452, 540, 1185, 2.6), (453, 540, 1090, 3.8), (454, 540, 600, 5.4), (455, 540, -330, 7.2), (456, 540, -830, 8.4), (457, 540, -2100, 10.)]          # frame, place and size of the large one: under its wings the next shot appears
FLAP, WIDE = 4.4, 3.5                                                    # pictures of the filmed wingbeat (45 to 53 long) that pass in one film frame, for small birds and for the large one
APP = [(63, 42), (89, 52), (114, 63), (145, 73), (185.99, 82.99), (186, 83), (268, 124), (370.99, 164.99), (371, 165), (454, 166), (536, 206)]    # film frame -> frame of the app's own time (screens/): it starts up in the boot shot, then goes through the three companies
def shot_of(f): return next(n for n, (a, b) in SHOTS.items() if a <= f <= b)
if __name__ == "__main__": print(FRAMES, SHOTS, [round(beat(b), 2) for b in CUTS.values()], round(FRAMES / FPS, 2))
