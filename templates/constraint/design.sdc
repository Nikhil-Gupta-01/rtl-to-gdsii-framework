# ============================================================
# CLOCK CONSTRAINTS
# ============================================================

create_clock \
    -name __CLOCK_PORT__ \
    -period __CLOCK_PERIOD__ \
    [get_ports __CLOCK_PORT__]

# ============================================================
# DESIGN-SPECIFIC CONSTRAINTS
# ============================================================

# Input delays
# Output delays
# Clock uncertainty
# Clock transition
# Timing exceptions
