source "$CONFIG"
cd "$SYNC_PATH/out/target/product/${DEVICE}" || exit 1
curl -sL https://raw.githubusercontent.com/Mikubill/transfer/master/install.sh | sh
./transfer wet recovery.tar
