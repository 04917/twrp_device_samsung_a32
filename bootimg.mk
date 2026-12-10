MKBOOTIMG := device/samsung/a32/mkbootimg

FLASH_IMAGE_TARGET ?= $(PRODUCT_OUT)/recovery.tar

ifneq ($(filter xz zstd,$(TW_ZBOOT_KERNEL_ALGO)),)
ZBOOT_SCRIPT := device/samsung/a32/zboot/build_zboot.sh
ZBOOT_DEPS := $(wildcard \
	device/samsung/a32/zboot/*.S \
	device/samsung/a32/zboot/*.c \
	device/samsung/a32/zboot/*.ld \
	device/samsung/a32/zboot/*.py \
	device/samsung/a32/zboot/include/*.h)
ZBOOT_RECOVERY_KERNEL := $(PRODUCT_OUT)/kernel-zboot.$(TW_ZBOOT_KERNEL_ALGO)

$(ZBOOT_RECOVERY_KERNEL): $(recovery_kernel) $(ZBOOT_SCRIPT) $(ZBOOT_DEPS)
	@echo "----- Building self-decompressing ARM64 kernel ($(TW_ZBOOT_KERNEL_ALGO)) ------"
	$(hide) $(ZBOOT_SCRIPT) --algo $(TW_ZBOOT_KERNEL_ALGO) --input $< --output $@

RECOVERYIMAGE_MKBOOTIMG_ARGS = $(subst --kernel $(recovery_kernel),--kernel $(ZBOOT_RECOVERY_KERNEL),$(INTERNAL_RECOVERYIMAGE_ARGS))
RECOVERYIMAGE_ZBOOT_DEP := $(ZBOOT_RECOVERY_KERNEL)
else
RECOVERYIMAGE_MKBOOTIMG_ARGS = $(INTERNAL_RECOVERYIMAGE_ARGS)
RECOVERYIMAGE_ZBOOT_DEP :=
endif

$(INSTALLED_BOOTIMAGE_TARGET): $(MKBOOTIMG) $(INTERNAL_BOOTIMAGE_FILES) $(BOOTIMAGE_EXTRA_DEPS)
	$(call pretty,"Target boot image: $@")
	$(hide) $(MKBOOTIMG) $(INTERNAL_BOOTIMAGE_ARGS) $(INTERNAL_MKBOOTIMG_VERSION_ARGS) $(BOARD_MKBOOTIMG_ARGS) --output $@
	$(hide) echo -n "SEANDROIDENFORCE" >> $@
	@echo "Made boot image: $@"

$(INSTALLED_RECOVERYIMAGE_TARGET): $(MKBOOTIMG) $(recovery_ramdisk) $(recovery_kernel) $(RECOVERYIMAGE_ZBOOT_DEP) $(RECOVERYIMAGE_EXTRA_DEPS)
	@echo "----- Making recovery image ------"
	$(hide) $(MKBOOTIMG) $(RECOVERYIMAGE_MKBOOTIMG_ARGS) $(INTERNAL_MKBOOTIMG_VERSION_ARGS) $(BOARD_MKBOOTIMG_ARGS) --output $@
	@echo "----- Lying about SEAndroid state to Samsung bootloader ------"
	$(hide) echo -n "SEANDROIDENFORCE" >> $@
	$(hide) size=$$(stat -c%s $@); max=$(BOARD_RECOVERYIMAGE_PARTITION_SIZE); \
		if [ "$$size" -gt "$$max" ]; then \
			echo "ERROR: $@ ($$size bytes) exceeds BOARD_RECOVERYIMAGE_PARTITION_SIZE ($$max bytes)!" >&2; \
			exit 1; \
		fi
	@echo "Made recovery image: $@"
	$(hide) tar -C $(PRODUCT_OUT) -c recovery.img > $(FLASH_IMAGE_TARGET)
	@echo "Made flashable $(FLASH_IMAGE_TARGET): $@"
