// Calling managed code through the il2cpp API exported by GameAssembly.
import Foundation

typealias RawPtr = UnsafeMutableRawPointer

enum Il2Cpp {
    static let core = "UnityEngine.CoreModule"

    static func klass(_ assembly: String, _ ns: String, _ name: String) -> RawPtr? {
        guard let a = il2cpp_domain_assembly_open(il2cpp_domain_get(), assembly) else { return nil }
        return il2cpp_class_from_name(il2cpp_assembly_get_image(a), ns, name)
    }

    /// A class from whichever assembly defines it
    static func klassAnywhere(_ ns: String, _ name: String) -> RawPtr? {
        var count = 0
        guard let assemblies = il2cpp_domain_get_assemblies(il2cpp_domain_get(), &count) else { return nil }
        for i in 0..<count {
            if let k = il2cpp_class_from_name(il2cpp_assembly_get_image(assemblies[i]), ns, name) { return k }
        }
        return nil
    }

    /// A method by name, parameter count and (optionally) parameter type names, e.g. "System.Int32";
    /// searches base classes too.
    static func method(_ klass: RawPtr?, _ name: String, _ argc: Int, _ params: String?...) -> RawPtr? {
        var k = klass
        while let cls = k {
            var iter: RawPtr? = nil
            while let m = il2cpp_class_get_methods(cls, &iter) {
                guard String(cString: il2cpp_method_get_name(m)) == name, Int(il2cpp_method_get_param_count(m)) == argc else { continue }
                let matches = params.enumerated().allSatisfy { i, p in
                    p == nil || il2cpp_type_get_name(il2cpp_method_get_param(m, UInt32(i))).map { String(cString: $0) } == p
                }
                if matches { return m }
            }
            k = il2cpp_class_get_parent(cls)
        }
        return nil
    }

    static func typeObject(_ klass: RawPtr?) -> RawPtr? {
        klass.flatMap { il2cpp_type_get_object(il2cpp_class_get_type($0)) }
    }

    /// Invokes a method; the result is boxed for value types. `threw` reports a managed exception.
    @discardableResult
    static func invoke(_ method: RawPtr?, _ obj: RawPtr? = nil, _ args: [RawPtr?] = [], threw: UnsafeMutablePointer<Bool>? = nil) -> RawPtr? {
        guard let method else { threw?.pointee = true; return nil }
        var exc: RawPtr? = nil
        var args = args
        let r = args.withUnsafeMutableBufferPointer { il2cpp_runtime_invoke(method, obj, $0.baseAddress, &exc) }
        threw?.pointee = exc != nil
        return r
    }

    /// Invokes with value-type arguments passed by address
    @discardableResult
    static func invoke<A>(_ method: RawPtr?, _ obj: RawPtr?, value a: A, threw: UnsafeMutablePointer<Bool>? = nil) -> RawPtr? {
        var a = a
        return withUnsafeMutableBytes(of: &a) { invoke(method, obj, [$0.baseAddress], threw: threw) }
    }

    static func unbox<T>(_ boxed: RawPtr?, _ def: T) -> T {
        boxed.map { il2cpp_object_unbox($0).load(as: T.self) } ?? def
    }

    /// Elements of a managed array (Il2CppArray header: klass, monitor, bounds, max_length)
    static func arrayData(_ array: RawPtr) -> RawPtr { array + 32 }

    static func objects(_ array: RawPtr?) -> [RawPtr] {
        guard let array else { return [] }
        let n = Int(il2cpp_array_length(array))
        let p = arrayData(array).assumingMemoryBound(to: RawPtr?.self)
        return (0..<n).compactMap { p[$0] }
    }

    private static let findObjectsOfType = method(klass(core, "UnityEngine", "Object"), "FindObjectsOfType", 2, "System.Type")

    /// Every loaded object of a class (Object.FindObjectsOfType(Type, false))
    static func findAll(_ klass: RawPtr?) -> [RawPtr] {
        guard let klass, let find = findObjectsOfType else { return [] }
        var includeInactive = false
        return withUnsafeMutableBytes(of: &includeInactive) { objects(invoke(find, nil, [typeObject(klass), $0.baseAddress])) }
    }
}
