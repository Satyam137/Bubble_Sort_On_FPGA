# Creates the bubble_bram Block Memory Generator IP used by top_module.v.
#
# Usage, from the Vivado Tcl console with the project open, in this folder:
#     source create_bram_ip.tcl
# If the project already has an older bubble_bram (the single-port version),
# remove that IP from the project first.
#
# Settings: True Dual Port RAM, 16 bits wide, 1024 deep (fills one RAMB18),
# initialized from inputs.coe, with the primitives output registers enabled
# on both ports, which gives a read latency of 2. Width, depth and latency
# must match DATA_WIDTH, ADDR_WIDTH and READ_LATENCY in top_module.v.

set coe_file [file normalize [file join [file dirname [info script]] inputs.coe]]

create_ip -name blk_mem_gen -vendor xilinx.com -library ip -module_name bubble_bram

set_property -dict [list \
    CONFIG.Memory_Type                 {True_Dual_Port_RAM} \
    CONFIG.Write_Width_A               {16} \
    CONFIG.Read_Width_A                {16} \
    CONFIG.Write_Depth_A               {1024} \
    CONFIG.Write_Width_B               {16} \
    CONFIG.Read_Width_B                {16} \
    CONFIG.Enable_A                    {Use_ENA_Pin} \
    CONFIG.Enable_B                    {Use_ENB_Pin} \
    CONFIG.Register_PortA_Output_of_Memory_Primitives {true} \
    CONFIG.Register_PortB_Output_of_Memory_Primitives {true} \
    CONFIG.Load_Init_File              {true} \
    CONFIG.Coe_File                    $coe_file \
    CONFIG.Fill_Remaining_Memory_Locations {true} \
] [get_ips bubble_bram]

generate_target all [get_ips bubble_bram]
