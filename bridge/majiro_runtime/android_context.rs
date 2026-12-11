// Link the locked upstream crate into the same image as the context bootstrap.
extern crate aether_majiro as _;

use std::ffi::c_void;

#[no_mangle]
pub unsafe extern "C" fn aether_majiro_set_android_context(vm: *mut c_void, context: *mut c_void) {
    ndk_context::initialize_android_context(vm, context);
}
