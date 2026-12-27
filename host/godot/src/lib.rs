//! The GDExtension entry: one class, `CouchHost` (RefCounted), over the core's C interface.
//!
//! Written by hand against the Godot 4.1 extension interface, so that one library loads in 4.1
//! and every later 4.x. Only functions of 4.1 are resolved. Each `CouchHost` holds its own
//! handle to the process's host from construction until it is freed.
//!
//! - `start() -> int` and `stop() -> int` give a status of the C interface; 0 is success.
//! - `call_json(request: String) -> String` gives the answer, or `{"error": reason, "status": n}`.
//! - `poll() -> String` gives what changed since this object's last poll, or `""`.
//! - `wait(timeout_ms: int) -> int` blocks as `couch_host_wait` does and gives its status. It is
//!   for a `Thread`, which is waited for before the library is unloaded.

use std::ffi::{c_char, c_void, CStr};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::atomic::{AtomicPtr, Ordering};
use std::sync::OnceLock;

use couch_host_core as capi;

/// The C interface's symbols are part of this library, so C# loads the same file.
pub use couch_host_core::{
    couch_host_abi_version, couch_host_acquire, couch_host_call, couch_host_free, couch_host_poll,
    couch_host_reason, couch_host_release, couch_host_start, couch_host_stop, couch_host_wait,
};

// Declarations of `gdextension_interface.h` as of Godot 4.1.

type VariantType = i32;
const TYPE_INT: VariantType = 2;
const TYPE_STRING: VariantType = 4;
const TYPE_STRING_NAME: VariantType = 21;
/// `StringName(String)`.
const STRING_NAME_FROM_STRING: i32 = 2;
const INITIALIZATION_SCENE: i32 = 2;
const METHOD_FLAG_NORMAL: u32 = 1;
const PROPERTY_USAGE_DEFAULT: u32 = 6;
const METADATA_NONE: i32 = 0;
const METADATA_INT_IS_INT64: i32 = 4;
const CALL_ERROR_INVALID_ARGUMENT: i32 = 2;
const CALL_ERROR_TOO_MANY_ARGUMENTS: i32 = 3;
const CALL_ERROR_TOO_FEW_ARGUMENTS: i32 = 4;

/// A `String` or `StringName` value: one pointer, where zero is the empty one.
type Opaque = usize;
type ObjectPtr = *mut c_void;
type PtrConstructor = unsafe extern "C" fn(*mut c_void, *const *const c_void);
type PtrDestructor = unsafe extern "C" fn(*mut c_void);
type FromType = unsafe extern "C" fn(*mut c_void, *mut c_void);
type ToType = unsafe extern "C" fn(*mut c_void, *mut c_void);

#[repr(C)]
struct CallError {
    error: i32,
    argument: i32,
    expected: i32,
}

type MethodCall = unsafe extern "C" fn(
    *mut c_void,
    *mut c_void,
    *const *const c_void,
    i64,
    *mut c_void,
    *mut CallError,
);
type MethodPtrCall =
    unsafe extern "C" fn(*mut c_void, *mut c_void, *const *const c_void, *mut c_void);

#[repr(C)]
struct PropertyInfo {
    variant_type: VariantType,
    name: *mut Opaque,
    class_name: *mut Opaque,
    hint: u32,
    hint_string: *mut Opaque,
    usage: u32,
}

#[repr(C)]
struct MethodInfo {
    name: *mut Opaque,
    method_userdata: *mut c_void,
    call_func: MethodCall,
    ptrcall_func: MethodPtrCall,
    method_flags: u32,
    has_return_value: u8,
    return_value_info: *mut PropertyInfo,
    return_value_metadata: i32,
    argument_count: u32,
    arguments_info: *mut PropertyInfo,
    arguments_metadata: *mut i32,
    default_argument_count: u32,
    default_arguments: *mut *mut c_void,
}

#[repr(C)]
struct ClassCreationInfo {
    is_virtual: u8,
    is_abstract: u8,
    set_func: *const c_void,
    get_func: *const c_void,
    get_property_list_func: *const c_void,
    free_property_list_func: *const c_void,
    property_can_revert_func: *const c_void,
    property_get_revert_func: *const c_void,
    notification_func: *const c_void,
    to_string_func: *const c_void,
    reference_func: *const c_void,
    unreference_func: *const c_void,
    create_instance_func: unsafe extern "C" fn(*mut c_void) -> ObjectPtr,
    free_instance_func: unsafe extern "C" fn(*mut c_void, *mut c_void),
    get_virtual_func: unsafe extern "C" fn(*mut c_void, *const Opaque) -> *const c_void,
    get_rid_func: *const c_void,
    class_userdata: *mut c_void,
}

#[repr(C)]
pub struct Initialization {
    minimum_initialization_level: i32,
    userdata: *mut c_void,
    initialize: unsafe extern "C" fn(*mut c_void, i32),
    deinitialize: unsafe extern "C" fn(*mut c_void, i32),
}

pub type GetProcAddress = unsafe extern "C" fn(*const c_char) -> Option<unsafe extern "C" fn()>;

macro_rules! interface {
    ($($name:ident: $signature:ty,)*) => {
        /// The interface functions this library uses, all present since Godot 4.1.
        struct Api {
            $($name: $signature,)*
        }

        impl Api {
            unsafe fn resolve(get: GetProcAddress) -> Option<Self> {
                Some(Self {
                    $($name: std::mem::transmute::<unsafe extern "C" fn(), $signature>(get(
                        concat!(stringify!($name), "\0").as_ptr().cast(),
                    )?),)*
                })
            }
        }
    };
}

interface! {
    string_new_with_utf8_chars_and_len: unsafe extern "C" fn(*mut Opaque, *const c_char, i64),
    string_to_utf8_chars: unsafe extern "C" fn(*const Opaque, *mut c_char, i64) -> i64,
    variant_get_ptr_constructor: unsafe extern "C" fn(VariantType, i32) -> Option<PtrConstructor>,
    variant_get_ptr_destructor: unsafe extern "C" fn(VariantType) -> Option<PtrDestructor>,
    variant_get_type: unsafe extern "C" fn(*const c_void) -> VariantType,
    get_variant_from_type_constructor: unsafe extern "C" fn(VariantType) -> Option<FromType>,
    get_variant_to_type_constructor: unsafe extern "C" fn(VariantType) -> Option<ToType>,
    classdb_construct_object: unsafe extern "C" fn(*const Opaque) -> ObjectPtr,
    object_set_instance: unsafe extern "C" fn(ObjectPtr, *const Opaque, *mut c_void),
    classdb_register_extension_class:
        unsafe extern "C" fn(*mut c_void, *const Opaque, *const Opaque, *const ClassCreationInfo),
    classdb_register_extension_class_method:
        unsafe extern "C" fn(*mut c_void, *const Opaque, *const MethodInfo),
    classdb_unregister_extension_class: unsafe extern "C" fn(*mut c_void, *const Opaque),
}

/// The interface plus the type functions looked up through it.
struct Godot {
    api: Api,
    string_name_from_string: PtrConstructor,
    destroy_string: PtrDestructor,
    destroy_string_name: PtrDestructor,
    variant_from_int: FromType,
    variant_from_string: FromType,
    int_from_variant: ToType,
    string_from_variant: ToType,
}

static GODOT: OnceLock<Godot> = OnceLock::new();
/// The engine's token for this library; it can differ after an unload and a load.
static LIBRARY: AtomicPtr<c_void> = AtomicPtr::new(std::ptr::null_mut());

impl Godot {
    unsafe fn resolve(get: GetProcAddress) -> Option<Self> {
        let api = Api::resolve(get)?;
        Some(Self {
            string_name_from_string: (api.variant_get_ptr_constructor)(
                TYPE_STRING_NAME,
                STRING_NAME_FROM_STRING,
            )?,
            destroy_string: (api.variant_get_ptr_destructor)(TYPE_STRING)?,
            destroy_string_name: (api.variant_get_ptr_destructor)(TYPE_STRING_NAME)?,
            variant_from_int: (api.get_variant_from_type_constructor)(TYPE_INT)?,
            variant_from_string: (api.get_variant_from_type_constructor)(TYPE_STRING)?,
            int_from_variant: (api.get_variant_to_type_constructor)(TYPE_INT)?,
            string_from_variant: (api.get_variant_to_type_constructor)(TYPE_STRING)?,
            api,
        })
    }

    /// Writes a new `String` over `out`, which holds no value or the empty one.
    unsafe fn new_string(&self, out: *mut Opaque, text: &[u8]) {
        (self.api.string_new_with_utf8_chars_and_len)(out, text.as_ptr().cast(), text.len() as i64);
    }

    unsafe fn read_string(&self, string: *const Opaque) -> Vec<u8> {
        let length = (self.api.string_to_utf8_chars)(string, std::ptr::null_mut(), 0);
        let mut bytes = vec![0_u8; usize::try_from(length).unwrap_or(0)];
        (self.api.string_to_utf8_chars)(string, bytes.as_mut_ptr().cast(), length);
        bytes
    }

    unsafe fn drop_string(&self, string: &mut Opaque) {
        (self.destroy_string)((string as *mut Opaque).cast());
    }

    /// Runs `body` with a `StringName` of `text`.
    unsafe fn with_name<T>(&self, text: &str, body: impl FnOnce(*mut Opaque) -> T) -> T {
        let mut string: Opaque = 0;
        let mut name: Opaque = 0;
        self.new_string(&mut string, text.as_bytes());
        let arguments = [(&string as *const Opaque).cast::<c_void>()];
        (self.string_name_from_string)((&mut name as *mut Opaque).cast(), arguments.as_ptr());
        let result = body(&mut name);
        (self.destroy_string_name)((&mut name as *mut Opaque).cast());
        self.drop_string(&mut string);
        result
    }
}

const CLASS: &str = "CouchHost";

#[derive(Clone, Copy)]
enum Method {
    Start,
    CallJson,
    Poll,
    Stop,
    Wait,
}

impl Method {
    const ALL: [Method; 5] = [
        Self::Start,
        Self::CallJson,
        Self::Poll,
        Self::Stop,
        Self::Wait,
    ];

    fn name(self) -> &'static str {
        match self {
            Self::Start => "start",
            Self::CallJson => "call_json",
            Self::Poll => "poll",
            Self::Stop => "stop",
            Self::Wait => "wait",
        }
    }

    /// The name and type of the one argument, for a method that takes one.
    fn argument(self) -> Option<(&'static str, VariantType)> {
        match self {
            Self::CallJson => Some(("request", TYPE_STRING)),
            Self::Wait => Some(("timeout_ms", TYPE_INT)),
            _ => None,
        }
    }

    fn return_type(self) -> VariantType {
        match self {
            Self::Start | Self::Stop | Self::Wait => TYPE_INT,
            Self::CallJson | Self::Poll => TYPE_STRING,
        }
    }
}

struct Instance {
    /// 0 when the core refused a handle; every method then answers `E_HANDLE`.
    handle: u64,
}

enum Argument {
    None,
    Text(Vec<u8>),
    Int(i64),
}

enum Value {
    Int(i64),
    Text(Vec<u8>),
}

/// Copies the text the core handed over and frees it.
unsafe fn take(text: *mut u8, length: usize) -> Vec<u8> {
    if text.is_null() {
        return Vec::new();
    }
    let bytes = std::slice::from_raw_parts(text, length).to_vec();
    capi::couch_host_free(text, length);
    bytes
}

fn error_text(status: i32) -> Vec<u8> {
    // The core's reasons are static ASCII without quotes or backslashes.
    let reason = unsafe { CStr::from_ptr(capi::couch_host_reason(status)) };
    format!(
        r#"{{"error":"{}","status":{status}}}"#,
        reason.to_string_lossy()
    )
    .into_bytes()
}

unsafe fn run(instance: &Instance, method: Method, argument: &Argument) -> Value {
    let request: &[u8] = match argument {
        Argument::Text(text) => text,
        _ => &[],
    };
    let mut text = std::ptr::null_mut();
    let mut length = 0;
    match method {
        Method::Start => Value::Int(capi::couch_host_start(instance.handle).into()),
        Method::Stop => Value::Int(capi::couch_host_stop(instance.handle).into()),
        Method::Wait => {
            let timeout = match *argument {
                Argument::Int(number) => number.clamp(0, u32::MAX.into()) as u32,
                _ => 0,
            };
            Value::Int(capi::couch_host_wait(instance.handle, timeout).into())
        }
        Method::CallJson => {
            let status = capi::couch_host_call(
                instance.handle,
                request.as_ptr(),
                request.len(),
                &mut text,
                &mut length,
            );
            Value::Text(if status == capi::OK {
                take(text, length)
            } else {
                error_text(status)
            })
        }
        Method::Poll => {
            let status = capi::couch_host_poll(instance.handle, &mut text, &mut length);
            Value::Text(if status == capi::OK {
                take(text, length)
            } else {
                error_text(status)
            })
        }
    }
}

fn method_of(userdata: *mut c_void) -> Method {
    Method::ALL[userdata as usize]
}

/// A call through `Variant`, as untyped GDScript makes it.
unsafe extern "C" fn call_method(
    userdata: *mut c_void,
    instance: *mut c_void,
    arguments: *const *const c_void,
    count: i64,
    result: *mut c_void,
    error: *mut CallError,
) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        let (Some(godot), false) = (GODOT.get(), instance.is_null()) else {
            return;
        };
        let method = method_of(userdata);
        let expected = i64::from(method.argument().is_some());
        if count != expected {
            (*error).error = if count > expected {
                CALL_ERROR_TOO_MANY_ARGUMENTS
            } else {
                CALL_ERROR_TOO_FEW_ARGUMENTS
            };
            (*error).expected = expected as i32;
            return;
        }
        let mut argument = Argument::None;
        if let Some((_, expected_type)) = method.argument() {
            let variant = *arguments;
            if (godot.api.variant_get_type)(variant) != expected_type {
                (*error).error = CALL_ERROR_INVALID_ARGUMENT;
                (*error).argument = 0;
                (*error).expected = expected_type;
                return;
            }
            argument = if expected_type == TYPE_INT {
                let mut number = 0_i64;
                (godot.int_from_variant)((&mut number as *mut i64).cast(), variant.cast_mut());
                Argument::Int(number)
            } else {
                let mut string: Opaque = 0;
                (godot.string_from_variant)(
                    (&mut string as *mut Opaque).cast(),
                    variant.cast_mut(),
                );
                let text = godot.read_string(&string);
                godot.drop_string(&mut string);
                Argument::Text(text)
            };
        }
        // `result` holds a nil Variant, which owns nothing.
        match run(&*instance.cast::<Instance>(), method, &argument) {
            Value::Int(mut number) => {
                (godot.variant_from_int)(result, (&mut number as *mut i64).cast());
            }
            Value::Text(text) => {
                let mut string: Opaque = 0;
                godot.new_string(&mut string, &text);
                (godot.variant_from_string)(result, (&mut string as *mut Opaque).cast());
                godot.drop_string(&mut string);
            }
        }
    }));
}

/// A call with typed values, as typed GDScript and other extensions make it.
unsafe extern "C" fn ptrcall_method(
    userdata: *mut c_void,
    instance: *mut c_void,
    arguments: *const *const c_void,
    result: *mut c_void,
) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        let (Some(godot), false) = (GODOT.get(), instance.is_null()) else {
            return;
        };
        let method = method_of(userdata);
        let argument = match method.argument() {
            Some((_, TYPE_INT)) => Argument::Int(*(*arguments).cast::<i64>()),
            Some(_) => Argument::Text(godot.read_string((*arguments).cast())),
            None => Argument::None,
        };
        match run(&*instance.cast::<Instance>(), method, &argument) {
            Value::Int(number) => *result.cast::<i64>() = number,
            Value::Text(text) => {
                // `result` holds a `String`, which is released before the new one.
                let string = result.cast::<Opaque>();
                godot.drop_string(&mut *string);
                godot.new_string(string, &text);
            }
        }
    }));
}

unsafe extern "C" fn create_instance(_userdata: *mut c_void) -> ObjectPtr {
    catch_unwind(|| {
        let Some(godot) = GODOT.get() else {
            return std::ptr::null_mut();
        };
        let object = godot.with_name("RefCounted", |name| {
            (godot.api.classdb_construct_object)(name)
        });
        if object.is_null() {
            return object;
        }
        let mut handle = 0;
        capi::couch_host_acquire(capi::ABI_VERSION, &mut handle);
        let instance = Box::into_raw(Box::new(Instance { handle }));
        godot.with_name(CLASS, |name| {
            (godot.api.object_set_instance)(object, name, instance.cast());
        });
        object
    })
    .unwrap_or(std::ptr::null_mut())
}

unsafe extern "C" fn free_instance(_userdata: *mut c_void, instance: *mut c_void) {
    let _ = catch_unwind(|| {
        if !instance.is_null() {
            let instance = Box::from_raw(instance.cast::<Instance>());
            capi::couch_host_release(instance.handle);
        }
    });
}

unsafe extern "C" fn get_virtual(_userdata: *mut c_void, _name: *const Opaque) -> *const c_void {
    std::ptr::null()
}

unsafe fn register_method(godot: &Godot, class: *mut Opaque, method: Method) {
    let mut empty: Opaque = 0;
    let mut no_hint: Opaque = 0;
    let info =
        |variant_type, name: *mut Opaque, empty: *mut Opaque, hint: *mut Opaque| PropertyInfo {
            variant_type,
            name,
            class_name: empty,
            hint: 0,
            hint_string: hint,
            usage: PROPERTY_USAGE_DEFAULT,
        };
    let (argument_name, argument_type) = method.argument().unwrap_or(("request", TYPE_STRING));
    let metadata = |variant_type| {
        if variant_type == TYPE_INT {
            METADATA_INT_IS_INT64
        } else {
            METADATA_NONE
        }
    };
    godot.with_name(method.name(), |name| {
        godot.with_name(argument_name, |argument_name| {
            let empty: *mut Opaque = &mut empty;
            let no_hint: *mut Opaque = &mut no_hint;
            let mut result = info(method.return_type(), empty, empty, no_hint);
            let mut argument = info(argument_type, argument_name, empty, no_hint);
            let mut argument_metadata = metadata(argument_type);
            let method_info = MethodInfo {
                name,
                method_userdata: method as usize as *mut c_void,
                call_func: call_method,
                ptrcall_func: ptrcall_method,
                method_flags: METHOD_FLAG_NORMAL,
                has_return_value: 1,
                return_value_info: &mut result,
                return_value_metadata: metadata(method.return_type()),
                argument_count: method.argument().is_some().into(),
                arguments_info: &mut argument,
                arguments_metadata: &mut argument_metadata,
                default_argument_count: 0,
                default_arguments: std::ptr::null_mut(),
            };
            (godot.api.classdb_register_extension_class_method)(
                LIBRARY.load(Ordering::Acquire),
                class,
                &method_info,
            );
        });
    });
}

unsafe extern "C" fn initialize(_userdata: *mut c_void, level: i32) {
    let _ = catch_unwind(|| {
        let (Some(godot), INITIALIZATION_SCENE) = (GODOT.get(), level) else {
            return;
        };
        let info = ClassCreationInfo {
            is_virtual: 0,
            is_abstract: 0,
            set_func: std::ptr::null(),
            get_func: std::ptr::null(),
            get_property_list_func: std::ptr::null(),
            free_property_list_func: std::ptr::null(),
            property_can_revert_func: std::ptr::null(),
            property_get_revert_func: std::ptr::null(),
            notification_func: std::ptr::null(),
            to_string_func: std::ptr::null(),
            reference_func: std::ptr::null(),
            unreference_func: std::ptr::null(),
            create_instance_func: create_instance,
            free_instance_func: free_instance,
            get_virtual_func: get_virtual,
            get_rid_func: std::ptr::null(),
            class_userdata: std::ptr::null_mut(),
        };
        godot.with_name(CLASS, |class| {
            godot.with_name("RefCounted", |parent| {
                (godot.api.classdb_register_extension_class)(
                    LIBRARY.load(Ordering::Acquire),
                    class,
                    parent,
                    &info,
                );
            });
            for method in Method::ALL {
                register_method(godot, class, method);
            }
        });
    });
}

unsafe extern "C" fn deinitialize(_userdata: *mut c_void, level: i32) {
    let _ = catch_unwind(|| {
        let (Some(godot), INITIALIZATION_SCENE) = (GODOT.get(), level) else {
            return;
        };
        godot.with_name(CLASS, |class| {
            (godot.api.classdb_unregister_extension_class)(LIBRARY.load(Ordering::Acquire), class);
        });
    });
}

/// The `entry_symbol` of the `.gdextension` file. Returns 0 when the engine lacks a function.
///
/// # Safety
/// Godot's extension loader calls it, with its own function table and a writable `initialization`.
#[no_mangle]
pub unsafe extern "C" fn couch_host_gdextension_init(
    get_proc_address: GetProcAddress,
    library: *mut c_void,
    initialization: *mut Initialization,
) -> u8 {
    catch_unwind(|| {
        if GODOT.get().is_none() {
            let Some(godot) = Godot::resolve(get_proc_address) else {
                return 0;
            };
            let _ = GODOT.set(godot);
        }
        LIBRARY.store(library, Ordering::Release);
        initialization.write(Initialization {
            minimum_initialization_level: INITIALIZATION_SCENE,
            userdata: std::ptr::null_mut(),
            initialize,
            deinitialize,
        });
        1
    })
    .unwrap_or(0)
}
