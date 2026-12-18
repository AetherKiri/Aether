package bitter.jnibridge;

import java.lang.invoke.MethodHandles;
import java.lang.reflect.Constructor;
import java.lang.reflect.InvocationHandler;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;

/** Bridges Unity interface proxies to native callbacks with modern default-method support. */
public final class JNIBridge {
    private static final Object[] EMPTY_ARGUMENTS = new Object[0];

    private static final class ProxyHandler implements InvocationHandler {
        private final Object lock = new Object();
        private long nativeHandle;

        ProxyHandler(long nativeHandle) {
            this.nativeHandle = nativeHandle;
        }

        void disable() {
            synchronized (lock) {
                nativeHandle = 0;
            }
        }

        @Override
        public Object invoke(Object proxy, Method method, Object[] arguments) throws Throwable {
            synchronized (lock) {
                if (nativeHandle == 0) {
                    return null;
                }
                try {
                    return JNIBridge.invoke(nativeHandle, method.getDeclaringClass(), method, arguments);
                } catch (NoSuchMethodError error) {
                    if (!method.isDefault()) {
                        throw error;
                    }
                    return invokeDefault(proxy, method, arguments);
                }
            }
        }

        @Override
        protected void finalize() throws Throwable {
            long handle;
            synchronized (lock) {
                handle = nativeHandle;
                nativeHandle = 0;
            }
            if (handle != 0) {
                try {
                    delete(handle);
                } catch (UnsatisfiedLinkError ignored) {
                    // Newer Unity players no longer register the legacy delete callback.
                }
            }
            super.finalize();
        }
    }

    private JNIBridge() {}

    static native void delete(long handle);

    static void disableInterfaceProxy(Object proxy) {
        if (proxy != null) {
            ((ProxyHandler) Proxy.getInvocationHandler(proxy)).disable();
        }
    }

    static native Object invoke(long handle, Class<?> declaringClass, Method method, Object[] arguments);

    static Object newInterfaceProxy(long handle, Class<?>[] interfaces) {
        return Proxy.newProxyInstance(JNIBridge.class.getClassLoader(), interfaces, new ProxyHandler(handle));
    }

    private static Object invokeDefault(Object proxy, Method method, Object[] arguments) throws Throwable {
        Object[] actualArguments = arguments != null ? arguments : EMPTY_ARGUMENTS;
        try {
            Method invokeDefault = InvocationHandler.class.getMethod(
                    "invokeDefault", Object.class, Method.class, Object[].class);
            return invokeDefault.invoke(null, proxy, method, actualArguments);
        } catch (NoSuchMethodException unavailable) {
            Class<?> declaringClass = method.getDeclaringClass();
            Constructor<MethodHandles.Lookup> constructor = MethodHandles.Lookup.class
                    .getDeclaredConstructor(Class.class, int.class);
            constructor.setAccessible(true);
            MethodHandles.Lookup lookup = constructor.newInstance(declaringClass, 2).in(declaringClass);
            return lookup.unreflectSpecial(method, declaringClass)
                    .bindTo(proxy)
                    .invokeWithArguments(actualArguments);
        } catch (InvocationTargetException error) {
            throw error.getCause();
        }
    }
}
