#=============================================================================
# Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.
# All Rights Reserved.
# Confidential and Proprietary - Qualcomm Technologies, Inc.
#=============================================================================

function configure_zram_parameters() {
	MemTotalStr=`cat /proc/meminfo | grep MemTotal`
	MemTotal=${MemTotalStr:16:8}

	low_ram=`getprop ro.config.low_ram`


	let RamSizeGB="( $MemTotal / 1048576 ) + 1"
	diskSizeUnit=M

	if [ $RamSizeGB -le 6 ]; then
		# Zram disk - 50%
		let zRamSizeMB="( $RamSizeGB * 1024 ) / 2"
	else
		# Zram disk - 75%
		let zRamSizeMB="( $RamSizeGB * 1024 ) * 3 / 4"
	fi

	# use MB avoid 32 bit overflow
	if [ $zRamSizeMB -gt 6144 ]; then
		let zRamSizeMB=6144
	fi

	# And enable lz4 zram compression for Go targets.
	if [ "$low_ram" == "true" ]; then
		echo lz4 > /sys/block/zram0/comp_algorithm
	fi

	if [ -f /sys/block/zram0/disksize ]; then
		if [ -f /sys/block/zram0/use_dedup ]; then
			echo 1 > /sys/block/zram0/use_dedup
		fi
		echo "$zRamSizeMB""$diskSizeUnit" > /sys/block/zram0/disksize

		# ZRAM may use more memory than it saves if SLAB_STORE_USER
		# debug option is enabled.
		if [ -e /sys/kernel/slab/zs_handle ]; then
			echo 0 > /sys/kernel/slab/zs_handle/store_user
		fi
		if [ -e /sys/kernel/slab/zspage ]; then
			echo 0 > /sys/kernel/slab/zspage/store_user
		fi

		mkswap /dev/block/zram0
		swapon /dev/block/zram0 -p 32758
	fi
}

function configure_read_ahead_kb_values() {
	MemTotalStr=`cat /proc/meminfo | grep MemTotal`
	MemTotal=${MemTotalStr:16:8}

	dmpts=$(ls /sys/block/*/queue/read_ahead_kb | grep -e dm -e mmc -e sd)
	# dmpts holds below read_ahead_kb nodes if exists:
	# /sys/block/dm-0/queue/read_ahead_kb to /sys/block/dm-10/queue/read_ahead_kb
	# /sys/block/sda/queue/read_ahead_kb to /sys/block/sdh/queue/read_ahead_kb

	# Set 128 for <= 4GB &
	# set 512 for >= 5GB targets.
	if [ $MemTotal -le 6291456 ]; then
		ra_kb=128
	elif [ $MemTotal -le 8388608 ]; then
		ra_kb=256
	else
		ra_kb=512
	fi
	if [ -f /sys/block/mmcblk0/bdi/read_ahead_kb ]; then
		echo $ra_kb > /sys/block/mmcblk0/bdi/read_ahead_kb
	fi
	if [ -f /sys/block/mmcblk0rpmb/bdi/read_ahead_kb ]; then
		echo $ra_kb > /sys/block/mmcblk0rpmb/bdi/read_ahead_kb
	fi
	for dm in $dmpts; do
		if [ `cat $(dirname $dm)/../removable` -eq 0 ]; then
			echo $ra_kb > $dm
		fi
	done
}

function configure_thp() {
	## Goal is to allow all allocations to use THP whilst minimizing allocaiton delays
	# Allow all eligibe page faults to use THP
	echo always > /sys/kernel/mm/transparent_hugepage/enabled
	# Prevent page faults on THP-elgible VMAs from causing reclaim or compaction
	echo never > /sys/kernel/mm/transparent_hugepage/defrag

	## Goal is to make khugepaged as inert as possible using the below settings
	# Prevent khugepaged from doing reclaim or compaction
	echo 0 > /sys/kernel/mm/transparent_hugepage/khugepaged/defrag
	# Minimize the number of pages that khugepaged will scan
	echo 1 > /sys/kernel/mm/transparent_hugepage/khugepaged/pages_to_scan
	# Maximize the amount of time that khugepaged is asleep for
	echo 4294967295 > /sys/kernel/mm/transparent_hugepage/khugepaged/scan_sleep_millisecs
	echo 4294967295 > /sys/kernel/mm/transparent_hugepage/khugepaged/alloc_sleep_millisecs
	# Restrict khugepaged promotions as much as possible. Only allow khugepaged to promote
	# if all pages in a VMA are (1) not invalid PTEs, (2) not swapped out PTEs, (3) not
	# shared PTEs.
	echo 0 > /sys/kernel/mm/transparent_hugepage/khugepaged/max_ptes_none
	echo 0 > /sys/kernel/mm/transparent_hugepage/khugepaged/max_ptes_swap
	echo 0 > /sys/kernel/mm/transparent_hugepage/khugepaged/max_ptes_shared
}

function configure_vm_params() {
	MemTotalStr=`cat /proc/meminfo | grep MemTotal`
	MemTotal=${MemTotalStr:16:8}
	let RamSizeGB="( $MemTotal / 1048576 ) + 1"

	# Set the min_free_kbytes and watermark_scale_factor
	if [ $RamSizeGB -gt 8 ] && [ $RamSizeGB -le 16 ]; then
		# 12GB, 16GB
		MinFreeKbytes=11584
		WatermarkScale=1
	elif [ $RamSizeGB -gt 6 ] && [ $RamSizeGB -le 8 ]; then
		# 8GB
		MinFreeKbytes=11584
		WatermarkScale=1
	elif [ $RamSizeGB -gt 3 ] && [ $RamSizeGB -le 6 ]; then
		# 4GB, 6GB
		MinFreeKbytes=7522
		WatermarkScale=20
	elif [ $RamSizeGB -gt 1 ] && [ $RamSizeGB -le 3 ]; then
		# 2GB, 3GB
		MinFreeKbytes=5792
		WatermarkScale=1
	else
		# 1GB
		MinFreeKbytes=4096
		WatermarkScale=1
	fi

	echo $MinFreeKbytes  > /proc/sys/vm/min_free_kbytes
	echo $WatermarkScale > /proc/sys/vm/watermark_scale_factor
	# We store min_free_kbytes into a vendor property so that the PASR
	# HAL can read and set the value for it.
	setprop vendor.memory.min_free_kbytes $MinFreeKbytes
}

function configure_memory_parameters() {
	# Set Memory parameters.

	configure_zram_parameters
	configure_read_ahead_kb_values
	configure_thp
	# Enabling or disabling thp will reset the value of min_free_kbytes
	# Call configure_vm_params after THP configuration
	configure_vm_params

	echo 100 > /proc/sys/vm/swappiness

	# Disable periodic kcompactd wakeups. We do not use THP, so having many
	# huge pages is not as necessary.
	echo 20 > /proc/sys/vm/compaction_proactiveness


	if [ -f /sys/devices/soc0/soc_id ]; then
		platformid=`cat /sys/devices/soc0/soc_id`
	fi

	#Set per-app max kgsl reclaim limit and per shrinker call limit
	if [ -f /sys/class/kgsl/kgsl/page_reclaim_per_call ]; then
		echo 19200 > /sys/class/kgsl/kgsl/page_reclaim_per_call
	fi
	if [ -f /sys/class/kgsl/kgsl/max_reclaim_limit ]; then
		echo 25600 > /sys/class/kgsl/kgsl/max_reclaim_limit
	fi

	while true; do
		ps_output=$(/vendor/bin/ps -A)
		pid=$(echo "$ps_output" | grep -E '\[?kswapd[0-9]*\]?' | tr -s ' ' | cut -d ' ' -f2)
		if [ -n "$pid" ]; then
			taskset_output=$(taskset -p ff $pid 2>&1)
			break
		else
			sleep 2
		fi
	done
}

configure_memory_parameters
DeviceName=`getprop ro.product.device`
if [ "$DeviceName" == "steppe" ] ; then
	echo 90 > /proc/sys/vm/watermark_scale_factor
fi
